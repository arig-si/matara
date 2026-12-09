defmodule Matara.Work.UseCases.Approvals do
  @moduledoc """
  The approvals of a Work Item: a runner asking a person to allow a tool call,
  and the person answering. They are kept in plain tables, have no aggregate
  and append no event.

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

  Only a person reads, lists and answers ApprovalRequests. A person who asks
  for one by id and is neither the customer of its Work Order nor an owner is
  refused; the lists hold only the requests the person may answer.

  A person answers a waiting request with one of its offered actions, by the
  same kind of statement, so of an answer and a close only one wins. Which
  requests a person may read and answer is
  `Matara.Work.Queries.Approvals.answerable/1`.

  The supplier of a Work Item claims its approvals, reads and releases its
  claim, raises, reads and closes its ApprovalRequests, records a permission it
  could not translate into one and reads the revision of its approvals.

  A waiting request is closed when it can no longer be answered: by
  `close_ended/1`, which `Matara.Work.Projections.ApprovalClosing` calls
  in the background, when its Work Item or its Work Order ends; when another session claims the approvals
  of its Work Item or its own session releases the claim; and by `close_run/2`
  when the runner token of its Run is revoked. A request closed this way is
  `item_ended`, `order_ended` or `session_lost`.

  The revision of a Work Item's approvals is the number of its requests that
  left `waiting`; it grows whenever one is answered or closed.

  Every command is refused once the Work Item or its Work Order has ended. No
  lock is taken: a command that checks the claim or the Work Item at the
  instant either changes acts on what it read.

  Raising, answering and closing a request and recording an untranslatable
  permission each write a History entry in the command's transaction and
  notify the History's subscribers after it commits. `close_ended/1` and
  `close_run/2` leave the notifying to their caller.
  """

  import Ecto.Query
  import Matara.Input, only: [parse_input: 2, parse_input: 3, parse_uuid: 1, invalid_input: 2]

  alias Matara.{Page, Repo, Revisions}
  alias Matara.Access.Scope
  alias Matara.Work.Events.{WorkItemAccepted, WorkItemCancelled}
  alias Matara.Work.{ApprovalClaim, ApprovalRequest, History}
  alias Matara.Work.{Ids, Queries, UseCases, WorkItemState}
  alias Matara.Work.Views.{WorkItem, WorkOrder}

  @ended_states WorkItemState.ended_strings()
  @session [runner_session_id: :id]

  @supplier_actions [
    :read_approval_claim,
    :claim_approvals,
    :release_approvals,
    :raise_approval_request,
    :read_approval_request,
    :close_approval_request,
    :record_untranslatable_permission,
    :read_approval_revision
  ]
  @person_actions [
    :list_approval_requests,
    :get_approval_request,
    :answer_approval_request,
    :list_waiting_approval_requests
  ]
  @verbs %{
    read_approval_claim: "read the approval claim of",
    claim_approvals: "claim the approvals of",
    release_approvals: "release the approvals of",
    raise_approval_request: "raise an ApprovalRequest on",
    read_approval_request: "read the ApprovalRequests of",
    close_approval_request: "close an ApprovalRequest of",
    record_untranslatable_permission: "record an untranslatable permission on",
    read_approval_revision: "read the approval revision of"
  }

  def get_approval_claim(scope, work_item_id) do
    with {:ok, item} <- authorize_supplier(scope, :read_approval_claim, work_item_id),
         do: get_claim(item)
  end

  def claim_approvals(scope, work_item_id, attrs) do
    with {:ok, item} <- authorize_supplier(scope, :claim_approvals, work_item_id),
         do: claim(scope, item, attrs)
  end

  def release_approvals(scope, work_item_id, attrs) do
    with {:ok, item} <- authorize_supplier(scope, :release_approvals, work_item_id),
         do: release(item, attrs)
  end

  def raise_approval_request(scope, work_item_id, attrs) do
    with {:ok, item} <- authorize_supplier(scope, :raise_approval_request, work_item_id),
         do: raise_request(scope, item, attrs)
  end

  def get_runner_approval_request(scope, work_item_id, id, params) do
    with {:ok, item} <- authorize_supplier(scope, :read_approval_request, work_item_id),
         do: get_request(item, id, params)
  end

  def close_approval_request(scope, work_item_id, id, attrs) do
    with {:ok, item} <- authorize_supplier(scope, :close_approval_request, work_item_id),
         do: close_request(item, id, attrs)
  end

  def record_untranslatable_permission(scope, work_item_id, attrs) do
    with {:ok, item} <-
           authorize_supplier(scope, :record_untranslatable_permission, work_item_id),
         do: record_untranslatable(item, attrs)
  end

  def approval_revision(scope, work_item_id) do
    with {:ok, item} <- authorize_supplier(scope, :read_approval_revision, work_item_id),
         do: revision(item)
  end

  def list_approval_requests(scope, page) do
    with :ok <- authorize(scope, :list_approval_requests),
         do: list_waiting(Queries.Approvals.answerable(scope), page)
  end

  def get_approval_request(scope, id) do
    with :ok <- authorize(scope, :get_approval_request),
         {:ok, request} <- answerable_request(scope, id, "read"),
         do: get(Queries.Approvals.answerable(scope), request.id)
  end

  def answer_approval_request(scope, id, attrs) do
    with :ok <- authorize(scope, :answer_approval_request),
         {:ok, request} <- answerable_request(scope, id, "answer"),
         do:
           answer(
             Queries.Approvals.answerable(scope),
             UseCases.WorkItems.user_id(scope),
             request.id,
             attrs
           )
  end

  def list_waiting_approval_requests(scope, work_order_id, page) do
    with :ok <- authorize(scope, :list_waiting_approval_requests),
         {:ok, %{id: id}} <-
           UseCases.WorkOrders.authorize_work_order(
             scope,
             :list_waiting_approval_requests,
             work_order_id
           ) do
      from(request in Queries.Approvals.waiting(Queries.Approvals.answerable(scope)),
        join: item in WorkItem,
        on: item.id == request.work_item_id,
        join: station in ^Revisions.stations(),
        on: station.id == item.station_id,
        where: request.work_order_id == ^id,
        select: %{
          id: request.id,
          work_item_id: request.work_item_id,
          station_id: station.id,
          station_name: station.name,
          tool_name: request.tool_name,
          title: request.title,
          state: request.state,
          raised_at: request.raised_at
        }
      )
      |> Page.paginate(:id, page, & &1)
    end
  end

  defp get_claim(item) do
    with :ok <- open(item), do: {:ok, receipt(current(item))}
  end

  defp claim(scope, item, attrs) do
    with {:ok, %{runner_session_id: id, expected_epoch: expected}} <-
           parse_input(attrs, @session ++ [expected_epoch: :integer]),
         :ok <- open(item) do
      Repo.transact(fn ->
        case take(item, id, scope.run, expected) do
          {1, [claim]} ->
            item
            |> requests()
            |> where([request], request.runner_session_id != ^id)
            |> close_all("session_lost", {:station, item.station_id})
            |> changed(receipt(claim))

          {0, _} ->
            with {:ok, receipt} <- held_by(item, id), do: {:ok, {:unchanged, receipt}}
        end
      end)
      |> notify(item)
    end
  end

  defp release(item, attrs) do
    with {:ok, %{runner_session_id: id}} <- parse_input(attrs, @session),
         :ok <- open(item) do
      released =
        from claim in ApprovalClaim,
          where: claim.work_item_id == ^item.id and claim.runner_session_id == ^id

      Repo.transact(fn ->
        case Repo.update_all(released, set: [runner_session_id: nil], inc: [epoch: 1]) do
          {1, _} ->
            item
            |> requests()
            |> where([request], request.runner_session_id == ^id)
            |> close_all("session_lost", {:station, item.station_id})
            |> changed(:ok)

          {0, _} ->
            replaced()
        end
      end)
      |> notify(item)
    end
  end

  defp raise_request(scope, item, attrs) do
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

  defp get_request(item, id, params) do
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

  defp close_request(item, id, attrs) do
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

  defp record_untranslatable(item, attrs) do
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

  defp list_waiting(requests, page) do
    with {:ok, work_order_id} <- work_order_filter(page["work_order_id"]) do
      requests
      |> where([request], request.state == "waiting")
      |> where_work_order(work_order_id)
      |> with_station()
      |> Page.paginate(:id, page, &project_with_station/1)
    end
  end

  defp get(requests, id) do
    case parse_uuid(id) do
      {:ok, id} ->
        requests
        |> where([request], request.id == ^id)
        |> with_station()
        |> Repo.one()
        |> case do
          nil -> {:error, :not_found}
          found -> {:ok, project_with_station(found)}
        end

      :error ->
        {:error, :not_found}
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

  defp answer(requests, user_id, id, attrs) do
    with %ApprovalRequest{} = request <- find(requests, id) || {:error, :not_found},
         {:ok, action} <- offered_action(request, attrs) do
      item = %{id: request.work_item_id, work_order_id: request.work_order_id}

      Repo.transact(fn ->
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
      end)
      |> notify(item)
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

  defp receipt(nil), do: %{epoch: 0, runner_session_id: nil, run: nil}
  defp receipt(claim), do: Map.take(claim, [:epoch, :runner_session_id, :run])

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

  defp find_request(item, id, session) do
    with {:ok, id} <- parse_uuid(id) do
      Repo.get_by(ApprovalRequest, id: id, work_item_id: item.id, runner_session_id: session)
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

  defp changed([], value), do: {:ok, {:unchanged, value}}
  defp changed(_closed, value), do: {:ok, {:changed, value}}

  defp find(requests, id) do
    case parse_uuid(id) do
      {:ok, id} -> Repo.one(where(requests, [request], request.id == ^id))
      :error -> nil
    end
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

  defp replaced, do: {:error, {:rule, "Approval session was replaced"}}

  defp answerable_request(scope, id, verb) do
    with {:ok, id} <- parse_request_id(id),
         %ApprovalRequest{} = request <- Repo.get(ApprovalRequest, id) || {:error, :not_found} do
      if Repo.exists?(where(Queries.Approvals.answerable(scope), [r], r.id == ^id)),
        do: {:ok, request},
        else:
          {:error,
           {:forbidden,
            "Only the customer of Work Order #{request.work_order_id} or an owner can " <>
              "#{verb} ApprovalRequest #{request.id}."}}
    end
  end

  defp parse_request_id(id) do
    case parse_uuid(id) do
      {:ok, id} -> {:ok, id}
      :error -> {:error, :not_found}
    end
  end

  defp authorize_supplier(scope, action, work_item_id) do
    with {:ok, item} <- Queries.WorkItems.find_item(work_item_id),
         :ok <- authorize(scope, action, item),
         do: {:ok, item}
  end

  defp authorize(%Scope{kind: :person}, action) when action in @person_actions, do: :ok
  defp authorize(_scope, _action), do: {:error, :forbidden}

  defp authorize(scope, action, item) when action in @supplier_actions do
    if UseCases.WorkItems.supplier?(item, scope),
      do: :ok,
      else:
        {:error,
         {:forbidden, "Only the supplier of Work Item #{item.id} can #{@verbs[action]} it."}}
  end
end
