defmodule Matara.CustomerMcp.Tasks do
  @moduledoc false

  import Ecto.Query

  alias Matara.{Accounts, History, Repo}
  alias Matara.Accounts.Scope
  alias Matara.CustomerMcp.{Store, TaskRow, WaitSupervisor}
  alias Matara.Work.Heartbeat
  alias MataraWeb.CustomerMcp.Result
  alias MataraWeb.Mcp.CustomerTools

  @retention_seconds 86_400
  @poll_interval_ms 2_000
  @access_errors [:forbidden, :not_found, :unauthenticated, :unauthorized]

  def rate_limit(%Scope{kind: :person, subject_id: id}, :tool),
    do: Store.rate_limit(id, "tool", 120)

  def rate_limit(%Scope{kind: :person, subject_id: id}, :task),
    do: Store.rate_limit(id, "task", 600)

  def rate_limit(_scope, _class), do: {:error, :unauthorized}

  def start(scope, args) do
    result =
      Store.transaction(fn ->
        with {:ok, scope} <- refresh_person(scope),
             :ok <- Store.lock_admission(scope.subject_id),
             {:wait, spec} <- wait_spec(scope, args),
             now = Store.now(),
             spec = Map.put(spec, :deadline_at, DateTime.add(now, spec.timeout_seconds, :second)),
             {:ok, fields} <- initial_outcome(CustomerTools.evaluate(scope, spec, false)),
             :ok <- check_capacity(scope.subject_id, now, fields.status) do
          insert_task(scope, spec, now, fields, 3)
        end
      end)

    with {:ok, task} <- result do
      if task.status == "working", do: WaitSupervisor.wake()
      {:ok, snapshot(task, "task")}
    end
  end

  def get(scope, id), do: access(scope, id, :get)
  def update(scope, id, _responses), do: access(scope, id, :update)

  def cancel(scope, id) do
    with {:ok, result} <- access(scope, id, :cancel) do
      id = String.downcase(id)
      Phoenix.PubSub.broadcast(Matara.PubSub, topic(id), {:wait_cancelled, id})
      {:ok, result}
    end
  end

  def subscribe(task) do
    Store.transaction(fn ->
      with {:ok, scope} <- refresh_person(creator(task)),
           :ok <- History.subscribe(scope, task.work_order_id),
           :ok <- Heartbeat.subscribe_order(task.work_order_id),
           :ok <- Phoenix.PubSub.subscribe(Matara.PubSub, topic(task.id)) do
        {:ok, :subscribed}
      end
    end)
  end

  def recheck(task, at) do
    outcome =
      Store.transaction(fn ->
        now = Store.now(at)

        with %TaskRow{} = current <- Repo.one(live_claim(task, now)) do
          apply_outcome(current, evaluate(current, now), at)
        else
          nil -> {:ok, :stop}
        end
      end)

    case outcome do
      {:error, :evaluation_failed} ->
        Store.transaction(fn -> apply_outcome(task, {:failed, Result.internal_error()}, at) end)

      other ->
        other
    end
  end

  def poll_interval_ms, do: @poll_interval_ms

  defp refresh_person(%Scope{kind: :person} = scope) do
    case Accounts.refresh_scope(scope) do
      {:ok, scope} -> {:ok, scope}
      {:error, :unauthenticated} -> {:error, :unauthorized}
    end
  end

  defp refresh_person(_scope), do: {:error, :unauthorized}

  defp wait_spec(scope, args) do
    case CustomerTools.call(scope, "wait_on_work_order", args) do
      {:wait, _spec} = wait -> wait
      {:error, reason} -> {:error, {:tool, reason}}
    end
  end

  defp initial_outcome(:pending), do: {:ok, %{status: "working"}}

  defp initial_outcome({:ok, payload}),
    do: {:ok, %{status: "completed", tool_result: Result.tool(payload)}}

  defp initial_outcome({:error, reason}), do: {:error, {:tool, reason}}

  defp check_capacity(person_id, now, status) do
    query =
      from task in TaskRow,
        where: task.person_id == ^person_id and task.expires_at > ^now,
        select: {count(), filter(count(), task.status == "working"), min(task.expires_at)}

    case Repo.one(query) do
      {_, working, _} when status == "working" and working >= 16 ->
        {:error, {:rate_limited, 2}}

      {retained, _, earliest} when retained >= 512 ->
        retry_after = earliest |> DateTime.diff(now, :microsecond) |> ceil_seconds()
        {:error, {:rate_limited, retry_after}}

      _ ->
        :ok
    end
  end

  defp ceil_seconds(microseconds), do: div(microseconds + 999_999, 1_000_000)

  defp insert_task(_scope, _spec, _now, _fields, 0), do: {:error, :internal}

  defp insert_task(scope, spec, now, fields, attempts) do
    attrs =
      Map.merge(spec, fields)
      |> Map.merge(%{
        id: Ecto.UUID.generate(),
        person_id: scope.subject_id,
        creator_token_id: scope.token_id,
        created_at: now,
        last_updated_at: now,
        expires_at: DateTime.add(spec.deadline_at, @retention_seconds, :second)
      })

    case Repo.insert_all(TaskRow, [attrs],
           on_conflict: :nothing,
           conflict_target: [:id],
           returning: true
         ) do
      {1, [task]} -> {:ok, task}
      {0, []} -> insert_task(scope, spec, now, fields, attempts - 1)
    end
  end

  defp access(scope, id, operation) do
    Store.transaction(fn ->
      with {:ok, scope} <- refresh_person(scope),
           {:ok, id} <- cast_task_id(id),
           %TaskRow{} = task <- owned_task(scope.subject_id, id, operation),
           :ok <-
             CustomerTools.authorize_result(scope, task.work_order_id, payload(task, operation)) do
        apply_operation(task, operation)
      else
        {:error, :unauthorized} -> {:error, :unauthorized}
        {:error, reason} when reason in @access_errors -> {:error, :unknown_task}
        {:error, _reason} -> {:error, :internal}
        missing when missing in [nil, :error] -> {:error, :unknown_task}
      end
    end)
  end

  defp cast_task_id(<<_::binary-size(36)>> = id), do: Ecto.UUID.cast(id)
  defp cast_task_id(_id), do: :error

  defp owned_task(person_id, id, operation) do
    now = Store.now()

    query =
      from task in TaskRow,
        where: task.id == ^id and task.person_id == ^person_id and task.expires_at > ^now

    Repo.one(if operation == :cancel, do: lock(query, "FOR UPDATE"), else: query)
  end

  defp payload(%TaskRow{tool_result: %{"structuredContent" => payload}}, :get), do: payload
  defp payload(_task, _operation), do: nil

  defp apply_operation(task, :get), do: {:ok, snapshot(task, "complete")}
  defp apply_operation(_task, :update), do: {:ok, Result.complete(%{})}

  defp apply_operation(%TaskRow{status: "working"} = task, :cancel) do
    now = Store.now()
    query = from row in TaskRow, where: row.id == ^task.id and row.expires_at > ^now

    case write_terminal(query, task, "cancelled", now, []) do
      {1, _} -> {:ok, Result.complete(%{})}
      {0, _} -> {:error, :unknown_task}
    end
  end

  defp apply_operation(_task, :cancel), do: {:ok, Result.complete(%{})}

  defp creator(task) do
    %Scope{kind: :person, subject_id: task.person_id, token_id: task.creator_token_id}
  end

  defp evaluate(task, now) do
    spec = Map.take(task, [:work_order_id, :on, :after_seq, :timeout_seconds, :deadline_at])

    with {:ok, scope} <- refresh_person(creator(task)) do
      case CustomerTools.evaluate(scope, spec, not before?(now, task.deadline_at)) do
        :pending -> :pending
        {:ok, payload} -> {:completed, Result.tool(payload)}
        {:error, reason} when reason in @access_errors -> :cancelled
        {:error, :internal} -> {:failed, Result.internal_error()}
        {:error, reason} -> {:completed, Result.tool_error(reason)}
      end
    else
      {:error, :unauthorized} -> :cancelled
    end
  rescue
    error in Postgrex.Error ->
      if permanent_query_error?(error) do
        Repo.rollback(:evaluation_failed)
      else
        reraise error, __STACKTRACE__
      end

    error in DBConnection.ConnectionError ->
      reraise error, __STACKTRACE__

    _error ->
      Repo.rollback(:evaluation_failed)
  end

  # SQLSTATE classes for bad data and invalid SQL.
  defp permanent_query_error?(%Postgrex.Error{
         postgres: %{pg_code: <<class::binary-size(2), _::binary>>}
       }) do
    class in ["22", "42"]
  end

  defp permanent_query_error?(_error), do: false

  defp apply_outcome(task, outcome, at) do
    # The evaluator does not hold a task lock. Sample the write clock only once
    # the row is locked so a worker cannot write using time sampled while waiting.
    locked = from row in claim(task), lock: "FOR UPDATE", select: row.id

    case Repo.one(locked) do
      nil -> {:ok, :stop}
      _id -> persist_outcome(task, outcome, Store.now(at))
    end
  end

  defp persist_outcome(task, outcome, now) do
    query = live_claim(task, now)

    case outcome do
      :pending ->
        case Repo.update_all(query, set: [lease_until: Store.lease_end(now)]) do
          {1, _} -> {:ok, {:pending, next_check(task, now)}}
          {0, _} -> {:ok, :stop}
        end

      :cancelled ->
        write_terminal(query, task, "cancelled", now, [])
        {:ok, :stop}

      {:completed, result} ->
        write_terminal(query, task, "completed", now, tool_result: result)
        {:ok, :stop}

      {:failed, error} ->
        write_terminal(query, task, "failed", now, rpc_error: error)
        {:ok, :stop}
    end
  end

  defp live_claim(task, now) do
    from row in claim(task), where: row.lease_until > ^now and row.expires_at > ^now
  end

  defp claim(task) do
    from row in TaskRow,
      where: row.id == ^task.id and row.status == "working" and row.lease_id == ^task.lease_id
  end

  defp write_terminal(query, task, status, now, outcome) do
    updated_at = if before?(now, task.last_updated_at), do: task.last_updated_at, else: now

    from(row in query, where: row.status == "working")
    |> Repo.update_all(
      set:
        [
          status: status,
          last_updated_at: updated_at,
          lease_id: nil,
          lease_until: nil
        ] ++ outcome
    )
  end

  defp next_check(task, now) do
    task.deadline_at |> DateTime.diff(now, :millisecond) |> max(1) |> min(@poll_interval_ms)
  end

  defp before?(left, right), do: DateTime.compare(left, right) == :lt

  defp snapshot(task, type) do
    fields = %{
      "resultType" => type,
      "taskId" => task.id,
      "status" => task.status,
      "createdAt" => DateTime.to_iso8601(task.created_at),
      "lastUpdatedAt" => DateTime.to_iso8601(task.last_updated_at),
      "ttlMs" => (task.timeout_seconds + @retention_seconds) * 1_000
    }

    case {type, task.status} do
      {_, "working"} ->
        Map.put(fields, "pollIntervalMs", @poll_interval_ms)

      {"complete", "completed"} ->
        Map.put(fields, "result", task.tool_result)

      {"complete", "failed"} ->
        Map.merge(fields, %{"error" => task.rpc_error, "statusMessage" => "Wait execution failed"})

      _ ->
        fields
    end
  end

  defp topic(id), do: "customer-mcp-wait:#{id}"
end
