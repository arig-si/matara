defmodule Matara.Work.Evented.Approvals do
  @moduledoc """
  The runner's side of the approvals of a Work Item: a runner asking a person
  to allow a tool call. They are kept in plain tables, have no aggregate and
  append no event.

  A runner session claims the approvals of its Work Item in
  `work_item_approval_claims`, one row per Work Item. The row's `epoch` grows
  with every claim and release. A claim names the `expected_epoch` it read and
  takes the row only while the epoch is still that one, so of two claims made
  on the same epoch one wins. A newer claim replaces the older session, whose
  commands are then refused. Claiming again with the session that holds the
  claim returns the claim.

  The session that holds the claim raises an ApprovalRequest, in
  `work_item_approval_requests`, reads it and closes it. Raising the same
  `request_id` again returns the stored request. A request is `waiting`, then
  `answered` or `closed`, and it leaves `waiting` in one statement that only
  changes a waiting request, so it leaves once.

  The revision of a Work Item's approvals is the number of its requests that
  left `waiting`; it grows whenever one is answered or closed.

  Every command is refused once the Work Item or its Work Order has ended. No
  lock is taken: a command that checks the claim or the Work Item at the
  instant either changes acts on what it read.

  Raising a request, closing one and recording an untranslatable permission
  each write a History entry in the command's transaction and notify the
  History's subscribers after it commits.
  """

  import Ecto.Query
  import Matara.Input, only: [parse_input: 2, parse_input: 3, parse_uuid: 1, invalid_input: 2]

  alias Matara.Repo
  alias Matara.Work.Evented.{ApprovalClaim, ApprovalRequest, History}
  alias Matara.Work.Views.{WorkItem, WorkOrder}

  @final_states ~w(accepted cancelled)
  @session [runner_session_id: :id]

  def get_claim(item) do
    with :ok <- open(item), do: {:ok, receipt(current(item))}
  end

  def claim(scope, item, attrs) do
    with {:ok, %{runner_session_id: id, expected_epoch: expected}} <-
           parse_input(attrs, @session ++ [expected_epoch: :integer]),
         :ok <- open(item) do
      case take(item, id, scope.run, expected) do
        {1, [claim]} -> {:ok, receipt(claim)}
        {0, _} -> held_by(item, id)
      end
    end
  end

  def release(item, attrs) do
    with {:ok, %{runner_session_id: id}} <- parse_input(attrs, @session),
         :ok <- open(item) do
      released =
        from claim in ApprovalClaim,
          where: claim.work_item_id == ^item.id and claim.runner_session_id == ^id

      case Repo.update_all(released, set: [runner_session_id: nil], inc: [epoch: 1]) do
        {1, _} -> :ok
        {0, _} -> replaced()
      end
    end
  end

  def raise_request(scope, item, attrs) do
    rules =
      @session ++
        [request_id: :id, tool_name: :nonempty_string, title: :nonempty_string, reason: :string]

    with {:ok, fields} <- parse_input(attrs, rules, [:reason]),
         {:ok, actions} <- ApprovalRequest.normalize_actions(attrs["offered_actions"]),
         {:ok, arguments_json} <- encode_arguments(attrs["arguments"]) do
      request =
        Map.merge(fields, %{
          work_item_id: item.id,
          work_order_id: item.work_order_id,
          attempt: item.attempt,
          run: scope.run,
          reason: fields[:reason],
          offered_actions: actions,
          arguments_json: arguments_json,
          state: "waiting",
          raised_at: DateTime.utc_now()
        })

      Repo.transact(fn ->
        with :ok <- open(item), :ok <- holds(item, fields.runner_session_id) do
          insert_request(item, request)
        end
      end)
      |> notify(item)
    end
  end

  def get_request(item, id, params) do
    with {:ok, %{runner_session_id: session}} <- parse_input(params, @session),
         :ok <- open(item),
         :ok <- holds(item, session),
         %ApprovalRequest{} = request <- find_request(item, id, session) do
      {:ok, ApprovalRequest.project(request)}
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  def close_request(item, id, attrs) do
    with {:ok, %{runner_session_id: session}} <- parse_input(attrs, @session) do
      Repo.transact(fn ->
        with :ok <- open(item),
             :ok <- holds(item, session),
             %ApprovalRequest{} = request <- find_request(item, id, session) do
          close_waiting(item, request)
        else
          nil -> {:error, :not_found}
          error -> error
        end
      end)
      |> notify(item)
    end
  end

  def record_untranslatable(item, attrs) do
    with {:ok, fields} <-
           parse_input(attrs, @session ++ [request_id: :id, tool_name: :nonempty_string]) do
      Repo.transact(fn ->
        with :ok <- open(item), :ok <- holds(item, fields.runner_session_id) do
          write_history(item, "approval_untranslatable", Map.delete(fields, :runner_session_id))
          {:ok, {:changed, :ok}}
        end
      end)
      |> notify(item)
    end
  end

  def revision(item) do
    with :ok <- open(item) do
      {:ok,
       Repo.aggregate(
         from(request in ApprovalRequest,
           where: request.work_item_id == ^item.id and request.state != "waiting"
         ),
         :count
       )}
    end
  end

  defp take(item, id, run, 0) do
    row = %{
      work_item_id: item.id,
      runner_session_id: id,
      run: run,
      epoch: 1,
      claimed_at: DateTime.utc_now()
    }

    Repo.insert_all(ApprovalClaim, [row],
      on_conflict: :nothing,
      conflict_target: :work_item_id,
      returning: true
    )
  end

  defp take(item, id, run, expected) do
    Repo.update_all(
      from(claim in ApprovalClaim,
        where: claim.work_item_id == ^item.id and claim.epoch == ^expected,
        select: claim
      ),
      set: [runner_session_id: id, run: run, claimed_at: DateTime.utc_now()],
      inc: [epoch: 1]
    )
  end

  defp held_by(item, id) do
    case current(item) do
      %ApprovalClaim{runner_session_id: ^id} = claim -> {:ok, receipt(claim)}
      _ -> replaced()
    end
  end

  defp holds(item, id) do
    case current(item) do
      %ApprovalClaim{runner_session_id: ^id} -> :ok
      _ -> replaced()
    end
  end

  defp current(item), do: Repo.get(ApprovalClaim, item.id)

  defp receipt(nil), do: %{epoch: 0, runner_session_id: nil}
  defp receipt(claim), do: Map.take(claim, [:epoch, :runner_session_id])

  defp insert_request(item, request) do
    case Repo.insert_all(ApprovalRequest, [request],
           on_conflict: :nothing,
           conflict_target: [:work_item_id, :request_id],
           returning: true
         ) do
      {1, [stored]} ->
        write_history(item, "approval_request_raised", history_detail(stored))
        {:ok, {:changed, {:created, ApprovalRequest.project(stored)}}}

      {0, []} ->
        stored =
          Repo.get_by!(ApprovalRequest, work_item_id: item.id, request_id: request.request_id)

        {:ok, {:unchanged, {:existing, ApprovalRequest.project(stored)}}}
    end
  end

  defp close_waiting(item, request) do
    waiting =
      from waiting in ApprovalRequest,
        where: waiting.id == ^request.id and waiting.state == "waiting",
        select: waiting

    case Repo.update_all(waiting,
           set: [state: "closed", closed_at: DateTime.utc_now(), close_reason: "callback_lost"]
         ) do
      {1, [closed]} ->
        write_history(item, "approval_request_closed", history_detail(closed))
        {:ok, {:changed, ApprovalRequest.project(closed)}}

      {0, _} ->
        {:ok, {:unchanged, ApprovalRequest.project(Repo.reload!(request))}}
    end
  end

  defp find_request(item, id, session) do
    with {:ok, id} <- parse_uuid(id) do
      Repo.get_by(ApprovalRequest, id: id, work_item_id: item.id, runner_session_id: session)
    else
      :error -> nil
    end
  end

  defp history_detail(request) do
    request
    |> Map.take([:request_id, :tool_name, :title, :close_reason])
    |> Map.put(:approval_request_id, request.id)
    |> Map.reject(fn {_field, value} -> is_nil(value) end)
  end

  defp write_history(item, kind, detail) do
    History.write(%{
      work_order_id: item.work_order_id,
      work_item_id: item.id,
      kind: kind,
      actor: {:station, item.station_id},
      detail: detail
    })
  end

  defp notify({:ok, {:changed, value}}, item) do
    History.notify(item.work_order_id)
    unwrap(value)
  end

  defp notify({:ok, {:unchanged, value}}, _item), do: unwrap(value)
  defp notify(error, _item), do: error

  defp unwrap(:ok), do: :ok
  defp unwrap({status, request}) when status in [:created, :existing], do: {:ok, status, request}
  defp unwrap(request), do: {:ok, request}

  defp open(item) do
    states =
      Repo.one(
        from current in WorkItem,
          join: work_order in WorkOrder,
          on: work_order.id == current.work_order_id,
          join: root in WorkItem,
          on: root.id == work_order.root_work_item_id,
          where: current.id == ^item.id,
          select: {current.state, root.state}
      )

    case states do
      {state, _root} when state in @final_states -> {:error, {:rule, "Work Item ended"}}
      {_state, root} when root in @final_states -> {:error, {:rule, "Work Order ended"}}
      _ -> :ok
    end
  end

  defp encode_arguments(arguments) do
    case Jason.encode(arguments) do
      {:ok, encoded} -> {:ok, encoded}
      {:error, _} -> invalid_input(:arguments, "must be a JSON value")
    end
  end

  defp replaced, do: {:error, {:rule, "Approval claim was replaced"}}
end
