defmodule Matara.Runtime.UseCases.Approvals do
  @moduledoc false

  import Ecto.Query

  import Matara.Input,
    only: [
      parse_input: 2,
      parse_input: 3,
      parse_uuid: 1,
      parse_counter: 2,
      max_bigint: 0,
      invalid_input: 2
    ]

  alias Matara.Access.Scope
  alias Matara.Page
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Runtime
  alias Matara.Runtime.ApprovalHistory
  alias Matara.Runtime.ApprovalRequest
  alias Matara.Runtime.Queries
  alias Matara.Runtime.Views.CurrentRun
  alias Matara.Work

  def raise_approval_request(%Scope{}, work_item_id, attrs) do
    with {:ok, item} <- Work.find_work_item(work_item_id), do: raise_request(item, attrs)
  end

  def get_runner_approval_request(%Scope{}, work_item_id, id, attrs) do
    with {:ok, item} <- Work.find_work_item(work_item_id),
         {:ok, run} <- query_run(attrs["run"]),
         do: get_request(item, id, run)
  end

  def close_approval_request(%Scope{}, work_item_id, id, attrs) do
    with {:ok, item} <- Work.find_work_item(work_item_id),
         {:ok, %{run: run}} <- parse_input(attrs, run: :integer),
         do: close_request(item, id, run)
  end

  def record_untranslatable_permission(%Scope{}, work_item_id, attrs) do
    with {:ok, item} <- Work.find_work_item(work_item_id),
         do: record_untranslatable(item, attrs)
  end

  def approval_revision(scope, work_item_id) do
    with {:ok, item} <- authorize_supplier(scope, :read_approval_revision, work_item_id),
         do: revision(item)
  end

  def list_approval_requests(scope, page) do
    with :ok <- Bodyguard.permit(Runtime, :list_approval_requests, scope),
         do: list_waiting(Queries.Approvals.answerable(scope), page)
  end

  def get_approval_request!(scope, id) do
    with {:ok, request} <- find_by_id(id),
         true <-
           Bodyguard.permit?(Runtime, :get_approval_request, scope, authorized(scope, request)),
         {:ok, found} <- get(Queries.Approvals.answerable(scope), request.id) do
      found
    else
      _ -> raise Ecto.NoResultsError, queryable: ApprovalRequest
    end
  end

  def answer_approval_request(scope, id, attrs) do
    with {:ok, request} <- find_by_id(id),
         :ok <-
           Bodyguard.permit(
             Runtime,
             :answer_approval_request,
             scope,
             authorized(scope, request)
           ),
         do:
           answer(
             Queries.Approvals.answerable(scope),
             scope.subject_id,
             request.id,
             attrs
           )
  end

  def list_waiting_approval_requests(scope, work_order_id, page) do
    with {:ok, %{id: id} = work_order} <- Work.fetch_work_order(work_order_id),
         :ok <- Bodyguard.permit(Runtime, :list_waiting_approval_requests, scope, work_order),
         {:ok, page} <-
           Page.paginate(
             from(request in Queries.Approvals.waiting(Queries.Approvals.answerable(scope)),
               where: request.work_order_id == ^id,
               select:
                 map(request, [
                   :id,
                   :work_item_id,
                   :station_id,
                   :tool_name,
                   :title,
                   :state,
                   :raised_at
                 ])
             ),
             :id,
             page,
             & &1
           ),
         do: {:ok, %{page | data: with_station_names(page.data)}}
  end

  defp raise_request(item, attrs) do
    rules = [
      run: :integer,
      request_id: :id,
      tool_name: :nonempty_string,
      title: :nonempty_string,
      reason: :string
    ]

    with {:ok, fields} <- parse_input(attrs, rules, [:reason]),
         {:ok, actions} <- ApprovalRequest.normalize_actions(attrs["offered_actions"]),
         {:ok, arguments_json} <- encode_arguments(attrs["arguments"]) do
      request =
        Map.merge(fields, %{
          work_item_id: item.id,
          work_order_id: item.work_order_id,
          station_id: item.station_id,
          attempt: item.attempt,
          reason: fields[:reason],
          offered_actions: actions,
          arguments_json: arguments_json,
          state: "waiting",
          raised_at: DateTime.utc_now()
        })

      fn ->
        with :ok <- open(item), :ok <- check_run(item, fields.run) do
          item
          |> requests()
          |> where([request], request.run < ^fields.run)
          |> close_all("session_lost", {:station, item.station_id})

          insert_request(item, request)
        end
      end
      |> Repo.transact()
      |> notify(item)
    end
  end

  defp get_request(item, id, run) do
    with :ok <- open(item),
         :ok <- check_run(item, run),
         %ApprovalRequest{} = request <- find_request(item, id, run) do
      {:ok, ApprovalRequest.project(request)}
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  defp close_request(item, id, run) do
    fn ->
      with :ok <- open(item),
           :ok <- check_run(item, run),
           %ApprovalRequest{} = request <- find_request(item, id, run) do
        close_waiting(item, request)
      else
        nil -> {:error, :not_found}
        error -> error
      end
    end
    |> Repo.transact()
    |> notify(item)
  end

  defp record_untranslatable(item, attrs) do
    rules = [run: :integer, request_id: :id, tool_name: :nonempty_string]

    with {:ok, %{run: run} = fields} <- parse_input(attrs, rules) do
      fn ->
        with :ok <- open(item), :ok <- check_run(item, run) do
          write_history(item, "approval_untranslatable", Map.delete(fields, :run))
          {:ok, {:changed, :ok}}
        end
      end
      |> Repo.transact()
      |> notify(item)
    end
  end

  defp query_run(run) do
    case parse_counter(run, 0..max_bigint()) do
      {:ok, run} -> {:ok, run}
      :error -> invalid_input(:run, "must be a whole number")
    end
  end

  defp list_waiting(requests, page) do
    with {:ok, work_order_id} <- work_order_filter(page["work_order_id"]) do
      requests
      |> where([request], request.state == "waiting")
      |> where_work_order(work_order_id)
      |> Page.paginate(:id, page, &project_with_station/1)
      |> case do
        {:ok, page} -> {:ok, %{page | data: with_station_names(page.data)}}
        error -> error
      end
    end
  end

  defp get(requests, id) do
    case parse_uuid(id) do
      {:ok, id} ->
        requests
        |> where([request], request.id == ^id)
        |> Repo.one()
        |> case do
          nil -> {:error, :not_found}
          found -> {:ok, hd(with_station_names([project_with_station(found)]))}
        end

      :error ->
        {:error, :not_found}
    end
  end

  defp project_with_station(request),
    do: Map.put(ApprovalRequest.project(request), :station_id, request.station_id)

  defp with_station_names(requests) do
    names = requests |> Enum.map(& &1.station_id) |> Enum.uniq() |> Revisions.station_names()
    Enum.map(requests, &Map.put(&1, :station_name, Map.get(names, &1.station_id)))
  end

  defp answer(requests, user_id, id, attrs) do
    with %ApprovalRequest{} = request <- find(requests, id) || {:error, :not_found},
         {:ok, action} <- offered_action(request, attrs) do
      item = %{id: request.work_item_id, work_order_id: request.work_order_id}

      fn ->
        with :ok <- open(item) do
          now = DateTime.utc_now()

          from(waiting in ApprovalRequest,
            where: waiting.id == ^request.id and waiting.state == "waiting",
            select: waiting
          )
          |> Repo.update_all(
            set: [
              state: "answered",
              action: action,
              answered_by_user_id: user_id,
              answered_at: now,
              closed_at: now
            ]
          )
          |> case do
            {1, [answered]} ->
              record(answered, "approval_request_answered", {:user, user_id})
              {:ok, {:changed, ApprovalRequest.project(answered)}}

            {0, _} ->
              left_waiting(Repo.reload!(request))
          end
        end
      end
      |> Repo.transact()
      |> notify(item)
    end
  end

  def close_ended(event) do
    {requests, reason} =
      case Work.work_item_ended_by(event) do
        {:work_order, id} -> {where(ApprovalRequest, work_order_id: ^id), "order_ended"}
        {:work_item, id} -> {where(ApprovalRequest, work_item_id: ^id), "item_ended"}
      end

    close_and_notify(requests, reason)
  end

  defp close_and_notify(requests, reason) do
    with {:ok, closed} <- Repo.transact(fn -> {:ok, close_all(requests, reason, :system)} end) do
      closed
      |> Enum.map(& &1.work_order_id)
      |> Enum.uniq()
      |> Enum.each(&ApprovalHistory.notify/1)
    end
  end

  def close_runner(work_item_id) do
    ApprovalRequest
    |> where(work_item_id: ^work_item_id)
    |> close_all("session_lost", :system)
  end

  def close_older_runs(work_item_id, run) do
    ApprovalRequest
    |> where([request], request.work_item_id == ^work_item_id and request.run < ^run)
    |> close_and_notify("session_lost")
  end

  defp revision(item) do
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

  defp check_run(item, run) do
    recorded =
      Repo.one(
        from current_run in CurrentRun,
          where: current_run.id == ^item.id,
          select: current_run.run
      ) || 0

    cond do
      run < recorded -> {:error, {:rule, "Approval run ended"}}
      run > recorded -> {:error, {:rule, "Approval run is not running yet"}}
      true -> :ok
    end
  end

  defp insert_request(item, request) do
    case Repo.insert_all(ApprovalRequest, [request],
           on_conflict: :nothing,
           conflict_target: [:work_item_id, :request_id],
           returning: true
         ) do
      {1, [stored]} ->
        record(stored, "approval_request_raised", {:station, item.station_id})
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
        record(closed, "approval_request_closed", {:station, item.station_id})
        {:ok, {:changed, ApprovalRequest.project(closed)}}

      {0, _} ->
        {:ok, {:unchanged, ApprovalRequest.project(Repo.reload!(request))}}
    end
  end

  defp find_request(item, id, run) do
    case parse_uuid(id) do
      {:ok, id} -> Repo.get_by(ApprovalRequest, id: id, work_item_id: item.id, run: run)
      :error -> nil
    end
  end

  defp requests(item), do: where(ApprovalRequest, work_item_id: ^item.id)

  defp close_all(requests, reason, actor) do
    {_count, closed} =
      Repo.update_all(
        from(request in requests, where: request.state == "waiting", select: request),
        set: [state: "closed", closed_at: DateTime.utc_now(), close_reason: reason]
      )

    Enum.each(closed, &record(&1, "approval_request_closed", actor))
    closed
  end

  defp find(requests, id) do
    case parse_uuid(id) do
      {:ok, id} -> Repo.one(where(requests, [request], request.id == ^id))
      :error -> nil
    end
  end

  defp work_order_filter(nil), do: {:ok, nil}

  defp work_order_filter(id) do
    case Work.parse_work_order_id(id) do
      {:ok, id} -> {:ok, id}
      :error -> invalid_input(:work_order_id, "must be a Work Order id")
    end
  end

  defp where_work_order(requests, nil), do: requests

  defp where_work_order(requests, work_order_id),
    do: where(requests, [request], request.work_order_id == ^work_order_id)

  defp offered_action(request, attrs) do
    action = if is_map(attrs), do: attrs["action"]

    if action in request.offered_actions,
      do: {:ok, action},
      else: invalid_input(:action, "must be one of: #{Enum.join(request.offered_actions, ", ")}")
  end

  defp left_waiting(%{state: "answered"}),
    do: {:error, {:rule, "ApprovalRequest was already answered"}}

  defp left_waiting(%{close_reason: reason}),
    do: {:error, {:rule, "ApprovalRequest closed: #{String.replace(reason, "_", " ")}"}}

  defp record(request, kind, actor) do
    ApprovalHistory.write(%{
      work_order_id: request.work_order_id,
      work_item_id: request.work_item_id,
      kind: kind,
      actor: actor,
      detail: history_detail(request)
    })
  end

  defp history_detail(request) do
    request
    |> Map.take([:request_id, :tool_name, :title, :action, :close_reason])
    |> Map.put(:approval_request_id, request.id)
    |> Map.reject(fn {_field, value} -> is_nil(value) end)
  end

  defp write_history(item, kind, detail) do
    ApprovalHistory.write(%{
      work_order_id: item.work_order_id,
      work_item_id: item.id,
      kind: kind,
      actor: {:station, item.station_id},
      detail: detail
    })
  end

  defp notify({:ok, {:changed, value}}, item) do
    ApprovalHistory.notify(item.work_order_id)
    unwrap(value)
  end

  defp notify({:ok, {:unchanged, value}}, _item), do: unwrap(value)
  defp notify(error, _item), do: error

  defp unwrap(:ok), do: :ok
  defp unwrap({status, request}) when status in [:created, :existing], do: {:ok, status, request}
  defp unwrap(request), do: {:ok, request}

  defp open(item) do
    if Work.ended_work_items([item.id]) == %{},
      do: :ok,
      else: {:error, {:rule, "Work Item ended"}}
  end

  defp encode_arguments(arguments) do
    case Jason.encode(arguments) do
      {:ok, encoded} -> {:ok, encoded}
      {:error, _} -> invalid_input(:arguments, "must be a JSON value")
    end
  end

  defp find_by_id(id) do
    with {:ok, id} <- parse_uuid(id),
         %ApprovalRequest{} = request <- Repo.get(ApprovalRequest, id) do
      {:ok, request}
    else
      _ -> {:error, :not_found}
    end
  end

  defp authorized(%Scope{kind: :user, role: role} = scope, request) when role != :owner,
    do: %{request: request, customer?: customer?(scope, request)}

  defp authorized(_scope, request), do: %{request: request, customer?: false}

  defp customer?(scope, %{work_order_id: work_order_id}),
    do: Work.customer_work_order_ids(scope, [work_order_id]) != []

  defp authorize_supplier(scope, action, work_item_id) do
    with {:ok, item} <- Work.find_work_item(work_item_id),
         :ok <- Bodyguard.permit(Runtime, action, scope, item),
         do: {:ok, item}
  end
end
