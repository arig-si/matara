defmodule Matara.Work.UseCases.Approvals do
  @moduledoc false

  import Ecto.Query
  import Matara.Input, only: [parse_input: 2, parse_input: 3, parse_uuid: 1, invalid_input: 2]

  alias Matara.{Page, Repo, Revisions}
  alias Matara.Access.Scope
  alias Matara.Work.Events.{WorkItemAccepted, WorkItemCancelled}
  alias Matara.Work.{ApprovalRequest, History}
  alias Matara.Work.{Ids, Queries, UseCases, WorkItemState}
  alias Matara.Work.Views.{WorkItem, WorkItemRunner, WorkOrder}

  @ended_states WorkItemState.ended_strings()

  def raise_approval_request(scope, work_item_id, attrs) do
    with {:ok, item} <- authorize_supplier(scope, work_item_id),
         do: raise_request(scope, item, attrs)
  end

  def get_runner_approval_request(scope, work_item_id, id) do
    with {:ok, item} <- authorize_supplier(scope, work_item_id),
         do: get_request(scope, item, id)
  end

  def close_approval_request(scope, work_item_id, id) do
    with {:ok, item} <- authorize_supplier(scope, work_item_id),
         do: close_request(scope, item, id)
  end

  def record_untranslatable_permission(scope, work_item_id, attrs) do
    with {:ok, item} <- authorize_supplier(scope, work_item_id),
         do: record_untranslatable(scope, item, attrs)
  end

  def approval_revision(scope, work_item_id) do
    with {:ok, item} <- authorize_supplier(scope, work_item_id),
         do: revision(item)
  end

  def list_approval_requests(scope, page) do
    with :ok <- authorize_person(scope),
         do: list_waiting(Queries.Approvals.answerable(scope), page)
  end

  def get_approval_request(scope, id) do
    with :ok <- authorize_person(scope),
         {:ok, found} <-
           answerable_request(with_station(Queries.Approvals.answerable(scope)), id),
         do: {:ok, project_with_station(found)}
  end

  def answer_approval_request(scope, id, attrs) do
    with :ok <- authorize_person(scope),
         {:ok, request} <- answerable_request(Queries.Approvals.answerable(scope), id),
         do: answer(request, UseCases.WorkItems.user_id(scope), attrs)
  end

  def list_waiting_approval_requests(scope, work_order_id, page) do
    with :ok <- authorize_person(scope),
         {:ok, %{id: id}} <-
           UseCases.WorkOrders.authorize_work_order(
             scope,
             :list_waiting_approval_requests,
             work_order_id
           ) do
      list_waiting(
        Queries.Approvals.answerable(scope),
        Map.put(page, "work_order_id", to_string(id))
      )
    end
  end

  defp raise_request(scope, item, attrs) do
    rules = [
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
          attempt: item.attempt,
          run: scope.run,
          reason: fields[:reason],
          offered_actions: actions,
          arguments_json: arguments_json,
          state: "waiting",
          raised_at: DateTime.utc_now()
        })

      with {:ok, {status, stored}} <-
             write(item.work_order_id, fn ->
               with :ok <- open(item), :ok <- current_run(scope, item) do
                 item
                 |> requests()
                 |> where([request], request.run < ^scope.run)
                 |> close_all("session_lost", {:station, item.station_id})

                 insert_request(item, request)
               end
             end),
           do: {:ok, status, stored}
    end
  end

  defp get_request(scope, item, id) do
    with :ok <- open(item),
         :ok <- current_run(scope, item),
         %ApprovalRequest{} = request <- find_request(scope, item, id) do
      {:ok, ApprovalRequest.project(request)}
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  defp close_request(scope, item, id) do
    write(item.work_order_id, fn ->
      with :ok <- open(item),
           :ok <- current_run(scope, item),
           %ApprovalRequest{} = request <- find_request(scope, item, id) do
        close_waiting(item, request)
      else
        nil -> {:error, :not_found}
        error -> error
      end
    end)
  end

  defp record_untranslatable(scope, item, attrs) do
    with {:ok, fields} <- parse_input(attrs, request_id: :id, tool_name: :nonempty_string) do
      with {:ok, :recorded} <-
             write(item.work_order_id, fn ->
               with :ok <- open(item), :ok <- current_run(scope, item) do
                 write_history(item, "approval_untranslatable", fields)
                 {:ok, :recorded}
               end
             end),
           do: :ok
    end
  end

  defp list_waiting(requests, page) do
    with {:ok, work_order_id} <- work_order_filter(page["work_order_id"]) do
      requests
      |> where([request], request.state == "waiting")
      |> where_work_order(work_order_id)
      |> with_station()
      |> Page.paginate(:id, page, &project_with_station/1)
    end
  end

  defp with_station(requests) do
    from request in requests,
      join: item in WorkItem,
      on: item.id == request.work_item_id,
      join: station in ^Revisions.stations(),
      on: station.id == item.station_id,
      select: %{
        id: request.id,
        request: request,
        station_id: station.id,
        station_name: station.name
      }
  end

  defp project_with_station(%{
         request: request,
         station_id: station_id,
         station_name: station_name
       }) do
    request
    |> ApprovalRequest.project()
    |> Map.merge(%{station_id: station_id, station_name: station_name})
  end

  defp answer(request, user_id, attrs) do
    with {:ok, action} <- offered_action(request, attrs) do
      write(request.work_order_id, fn ->
        with :ok <- open(%{id: request.work_item_id}) do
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
              {:ok, ApprovalRequest.project(answered)}

            {0, _} ->
              left_waiting(Repo.reload!(request))
          end
        end
      end)
    end
  end

  def close_ended(%type{} = event) when type in [WorkItemAccepted, WorkItemCancelled] do
    root? =
      Repo.exists?(
        from work_order in WorkOrder,
          where:
            work_order.id == ^event.work_order_id and
              work_order.root_work_item_id == ^event.work_item_id
      )

    if root?,
      do:
        close_all(
          where(ApprovalRequest, work_order_id: ^event.work_order_id),
          "order_ended",
          :system
        ),
      else:
        close_all(
          where(ApprovalRequest, work_item_id: ^event.work_item_id),
          "item_ended",
          :system
        )
  end

  def close_ended(_event), do: []

  def close_run(_work_item_id, nil), do: []

  def close_run(work_item_id, run) do
    ApprovalRequest
    |> where(work_item_id: ^work_item_id, run: ^run)
    |> close_all("session_lost", :system)
  end

  def close_older_runs(work_item_id, run) do
    ApprovalRequest
    |> where([request], request.work_item_id == ^work_item_id and request.run < ^run)
    |> close_all("session_lost", :system)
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

  defp current_run(scope, item) do
    runner = from runner in WorkItemRunner, where: runner.id == ^item.id, select: runner.run
    requests = from request in requests(item), select: max(request.run)

    if scope.run < max(Repo.one(runner) || 0, Repo.one(requests) || 0),
      do: {:error, {:rule, "Approval run ended"}},
      else: :ok
  end

  defp insert_request(item, request) do
    case Repo.insert_all(ApprovalRequest, [request],
           on_conflict: :nothing,
           conflict_target: [:work_item_id, :request_id],
           returning: true
         ) do
      {1, [stored]} ->
        record(stored, "approval_request_raised", {:station, item.station_id})
        {:ok, {:created, ApprovalRequest.project(stored)}}

      {0, []} ->
        stored =
          Repo.get_by!(ApprovalRequest, work_item_id: item.id, request_id: request.request_id)

        {:ok, {:existing, ApprovalRequest.project(stored)}}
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
        {:ok, ApprovalRequest.project(closed)}

      {0, _} ->
        {:ok, ApprovalRequest.project(Repo.reload!(request))}
    end
  end

  defp find_request(scope, item, id) do
    with {:ok, id} <- parse_uuid(id) do
      Repo.get_by(ApprovalRequest, id: id, work_item_id: item.id, run: scope.run)
    else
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

  defp work_order_filter(nil), do: {:ok, nil}

  defp work_order_filter(id) do
    case Ids.parse_work_order_id(id) do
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
    History.write(%{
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
    History.write(%{
      work_order_id: item.work_order_id,
      work_item_id: item.id,
      kind: kind,
      actor: {:station, item.station_id},
      detail: detail
    })
  end

  defp write(work_order_id, fun) do
    with {:ok, result} <- Repo.transact(fun) do
      History.notify(work_order_id)
      {:ok, result}
    end
  end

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
      {state, _root} when state in @ended_states -> {:error, {:rule, "Work Item ended"}}
      {_state, root} when root in @ended_states -> {:error, {:rule, "Work Order ended"}}
      _ -> :ok
    end
  end

  defp encode_arguments(arguments) do
    case Jason.encode(arguments) do
      {:ok, encoded} -> {:ok, encoded}
      {:error, _} -> invalid_input(:arguments, "must be a JSON value")
    end
  end

  defp answerable_request(requests, id) do
    case parse_uuid(id) do
      {:ok, id} ->
        case Repo.one(where(requests, [request], request.id == ^id)) do
          nil -> refuse(id)
          found -> {:ok, found}
        end

      :error ->
        {:error, :not_found}
    end
  end

  defp refuse(id) do
    case Repo.get(ApprovalRequest, id) do
      nil ->
        {:error, :not_found}

      request ->
        {:error,
         {:forbidden,
          "Only the customer of Work Order #{request.work_order_id} or an owner can " <>
            "read or answer ApprovalRequest #{request.id}."}}
    end
  end

  defp authorize_supplier(scope, work_item_id) do
    with {:ok, item} <- Queries.WorkItems.find_item(work_item_id) do
      if UseCases.WorkItems.supplier?(item, scope),
        do: {:ok, item},
        else:
          {:error,
           {:forbidden, "Only the supplier of Work Item #{item.id} can act on its approvals."}}
    end
  end

  defp authorize_person(%Scope{kind: :person}), do: :ok
  defp authorize_person(_scope), do: {:error, :forbidden}
end
