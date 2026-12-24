defmodule Matara.Runtime.UseCases.Approvals do
  @moduledoc false

  import Ecto.Query
  import Matara.Input, only: [parse_input: 3, invalid_input: 2]

  alias Matara.Access.Scope
  alias Matara.Page
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Runtime
  alias Matara.Runtime.ApprovalHistory
  alias Matara.Runtime.ApprovalRequest
  alias Matara.Runtime.Views.ApprovalHistoryEntry
  alias Matara.Work

  def answerable(%Scope{kind: :user, role: :owner}), do: ApprovalRequest

  def answerable(%Scope{kind: :user} = scope) do
    work_order_ids =
      Repo.all(from request in ApprovalRequest, distinct: true, select: request.work_order_id)

    customer_of = Work.customer_work_order_ids(scope, work_order_ids)
    from request in ApprovalRequest, where: request.work_order_id in ^customer_of
  end

  def answerable(_scope), do: from(request in ApprovalRequest, where: false)

  def list_approval_requests(scope, page) do
    with :ok <- Bodyguard.permit(Runtime, :list_approval_requests, scope),
         do: list_waiting(answerable(scope), page)
  end

  def list_approval_history(scope, work_order_id, page) do
    work_order = Work.get_work_order!(scope, work_order_id, preload_only: [])

    with {:ok, filters} <- parse_input(page, [order: ~w(asc desc)], [:order]) do
      ApprovalHistoryEntry
      |> where([entry], entry.work_order_id == ^work_order.id)
      |> Page.paginate_by_seq(page, history_order(filters), &Function.identity/1)
    end
  end

  defp history_order(%{order: "desc"}), do: :desc
  defp history_order(_filters), do: :asc

  def get_approval_request!(scope, id) do
    request = Repo.get!(answerable(scope), id)
    hd(with_station_names([ApprovalRequest.project(request)]))
  end

  def answer_approval_request(scope, id, attrs) do
    with {:ok, request} <- find_by_id(id),
         :ok <-
           Bodyguard.permit(
             Runtime,
             :answer_approval_request,
             scope,
             %{request: request, customer?: customer?(scope, request)}
           ),
         do:
           answer(
             answerable(scope),
             scope.subject_id,
             request.id,
             attrs
           )
  end

  defp list_waiting(requests, page) do
    requests
    |> where([request], request.state == "waiting")
    |> where_work_order(page["work_order_id"])
    |> Page.paginate(:id, page, &ApprovalRequest.project/1)
    |> case do
      {:ok, page} -> {:ok, %{page | data: with_station_names(page.data)}}
      error -> error
    end
  end

  defp with_station_names(requests) do
    names = requests |> Enum.map(& &1.station_id) |> Enum.uniq() |> Revisions.station_names()
    Enum.map(requests, &%{&1 | station_name: Map.get(names, &1.station_id)})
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
              {:ok, ApprovalRequest.project(answered)}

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
    with {:ok, closed} <- Repo.transact(fn -> {:ok, close_all(requests, reason)} end) do
      closed
      |> Enum.map(& &1.work_order_id)
      |> Enum.uniq()
      |> Enum.each(&ApprovalHistory.notify/1)
    end
  end

  defp close_all(requests, reason) do
    {_count, closed} =
      Repo.update_all(
        from(request in requests, where: request.state == "waiting", select: request),
        set: [state: "closed", closed_at: DateTime.utc_now(), close_reason: reason]
      )

    Enum.each(closed, &record(&1, "approval_request_closed", :system))
    closed
  end

  defp find(requests, id) do
    Repo.one(where(requests, [request], request.id == ^id))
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

  defp notify({:ok, _request} = answered, item) do
    ApprovalHistory.notify(item.work_order_id)
    answered
  end

  defp notify(error, _item), do: error

  defp open(item) do
    if Work.ended_work_items([item.id]) == %{},
      do: :ok,
      else: {:error, {:rule, "Work Item ended"}}
  end

  defp find_by_id(id) do
    case Repo.get(ApprovalRequest, id) do
      nil -> {:error, :not_found}
      request -> {:ok, request}
    end
  end

  defp customer?(%Scope{kind: :user} = scope, %{work_order_id: work_order_id}),
    do: Work.customer_work_order_ids(scope, [work_order_id]) != []

  defp customer?(_scope, _request), do: false
end
