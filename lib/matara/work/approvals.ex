defmodule Matara.Work.Approvals do
  @moduledoc "ApprovalRequests and the runner sessions that own their held callbacks."

  import Ecto.Query
  import Matara.Work.Access, only: [item: 2]
  alias Matara.Revisions.Station
  alias Matara.{Accounts, History, Repo}

  alias Matara.Work.{
    Access,
    ApprovalRequest,
    ApprovalSession,
    Ask,
    Input,
    Item,
    Order,
    Page,
    Transaction
  }

  @session_fields [run: :integer, runner_session_id: :id]

  def list_approval_requests(scope, page) do
    with :ok <- require_kind(scope, :person),
         {:ok, filters} <- Input.parse(page, [work_order_id: :id], [:work_order_id]) do
      query = waiting_for_person(scope, filters[:work_order_id])
      Page.list(with_station(query), :id, page, &project_joined/1)
    end
  end

  @doc false
  def list_approval_signals(%{kind: :person} = scope, order_id, page) do
    query =
      from [request, item, _order] in waiting_for_person(scope, order_id),
        join: station in Station,
        on: station.id == item.station_id,
        select: %{
          id: request.id,
          work_item_id: item.id,
          station_id: station.id,
          station_name: station.name,
          tool_name: request.tool_name,
          title: request.title,
          state: request.state,
          raised_at: request.raised_at
        }

    Page.list(query, :id, page, fn request ->
      request
      |> Map.delete(:id)
      |> Map.put(:approval_request_id, request.id)
      |> Map.put(:raised_at, DateTime.to_iso8601(request.raised_at))
    end)
  end

  defp waiting_for_person(scope, order_id) do
    query = person_requests(ApprovalRequest.waiting(), scope)

    if order_id,
      do: where(query, [_, item], item.order_id == ^order_id),
      else: query
  end

  def get_approval_request(scope, id) do
    with :ok <- require_kind(scope, :person),
         {:ok, joined} <- person_request(scope, id) do
      {:ok, project_joined(joined)}
    end
  end

  def answer_approval_request(scope, id, attrs) do
    Transaction.run(scope, "approval_request_answered", fn ->
      with :ok <- require_kind(scope, :person),
           {:ok, %{item: item}} <- person_request(scope, id),
           {:ok, order} <- Transaction.lock(item.order_id),
           {:ok, %{request: request, item: item, station: station}} <- person_request(scope, id),
           :ok <- require_waiting(request),
           :ok <- ApprovalSession.verify_request(order, item, request),
           {:ok, action} <- offered_action(request, attrs) do
        now = DateTime.utc_now()

        answered =
          request
          |> Ecto.Changeset.change(
            state: "answered",
            action: action,
            answered_by_id: scope.subject_id,
            answered_at: now,
            closed_at: now
          )
          |> Repo.update!()

        {:ok, order, ApprovalRequest.project(answered, item, station), [item], detail(request)}
      end
    end)
  end

  # Waiting ApprovalRequests the person may answer, per Work Order, for the Work Orders list.
  def waiting_by_order(%{kind: :person} = scope) do
    from [request, item] in person_requests(ApprovalRequest.waiting(), scope),
      group_by: item.order_id,
      select: %{
        order_id: item.order_id,
        count: count(),
        oldest_at: type(min(request.raised_at), :utc_datetime_usec)
      }
  end

  def needs_you_order_count(scope) do
    with :ok <- require_kind(scope, :person) do
      approvals =
        ApprovalRequest.waiting()
        |> person_requests(scope)
        |> select([_, item], %{order_id: item.order_id})

      orders = Ask.open_orders(scope) |> union(^approvals)
      Repo.one(from order in subquery(orders), select: count())
    else
      _ -> 0
    end
  end

  def get_session(scope, item_id, params) do
    runner_command(scope, item_id, nil, fn _scope, order, item ->
      with {:ok, params} <- ApprovalSession.parse_query_run(params),
           {:ok, %{run: run}} <- Input.parse(params, run: :integer),
           :ok <- ApprovalSession.open(order, item),
           :ok <- ApprovalSession.eligible_run(item, run, :claim) do
        unchanged(order, %{epoch: item.approval_epoch})
      end
    end)
  end

  def claim_session(scope, item_id, attrs) do
    result =
      runner_command(scope, item_id, nil, fn scope, order, item ->
        with {:ok, %{run: run} = values} <-
               Input.parse(attrs, @session_fields ++ [expected_epoch: :integer]),
             :ok <- ApprovalSession.open(order, item),
             :ok <- ApprovalSession.eligible_run(item, run, :claim) do
          case ApprovalSession.claim(scope, item, values) do
            {:claimed, receipt} -> close_waiting(order, item, receipt, "session_lost")
            {:existing, receipt} -> unchanged(order, receipt)
            {:fenced, error} -> unchanged(order, error)
            {:error, _} = error -> error
          end
        end
      end)

    case result do
      {:ok, {:error, _} = error} -> error
      result -> result
    end
  end

  def release_session(scope, item_id, params) do
    result =
      runner_command(scope, item_id, nil, fn scope, order, item ->
        with {:ok, params} <- ApprovalSession.parse_query_run(params),
             {:ok, session} <- Input.parse(params, @session_fields),
             :ok <- ApprovalSession.verify(scope, order, item, session) do
          ApprovalSession.advance(item)
          close_waiting(order, item, nil, "session_lost")
        end
      end)

    with {:ok, nil} <- result, do: :ok
  end

  def raise_request(scope, item_id, attrs) do
    result =
      runner_command(scope, item_id, "approval_request_raised", fn scope, order, item ->
        rules =
          @session_fields ++
            [
              request_id: :id,
              tool_name: :nonempty_string,
              title: :nonempty_string,
              reason: :string
            ]

        with {:ok, fields} <- Input.parse(attrs, rules, [:reason]),
             :ok <- ApprovalSession.verify(scope, order, item, fields),
             {:ok, actions} <- ApprovalRequest.normalize_actions(attrs["offered_actions"]),
             {:ok, arguments_json} <- encode_arguments(attrs["arguments"]) do
          fields =
            fields
            |> Map.put(:offered_actions, actions)
            |> Map.put_new(:reason, nil)

          case Repo.get_by(ApprovalRequest,
                 item_id: item.id,
                 runner_session_id: fields.runner_session_id,
                 request_id: fields.request_id
               ) do
            nil ->
              request =
                struct!(
                  ApprovalRequest,
                  Map.merge(fields, %{
                    arguments_json: arguments_json,
                    item_id: item.id,
                    attempt: item.attempt,
                    raised_at: DateTime.utc_now()
                  })
                )
                |> Repo.insert!()

              {:ok, order, {:created, project(request, item)}, [item], detail(request)}

            request ->
              if ApprovalRequest.same_payload?(request, fields, attrs["arguments"]),
                do: unchanged(order, {:existing, project(request, item)}),
                else: {:error, {:rule, "ApprovalRequest retry used a different payload"}}
          end
        end
      end)

    with {:ok, {status, request}} <- result, do: {:ok, status, request}
  end

  def record_diagnostic(scope, item_id, request_id, attrs) do
    result =
      runner_command(scope, item_id, "approval_untranslatable", fn scope, order, item ->
        with {:ok, %{tool_name: tool_name} = fields} <-
               Input.parse(attrs, @session_fields ++ [tool_name: :nonempty_string]),
             :ok <- ApprovalSession.verify(scope, order, item, fields) do
          case History.approval_diagnostic_tool(item.id, request_id) do
            nil -> {:ok, order, nil, [item], %{request_id: request_id, tool_name: tool_name}}
            ^tool_name -> unchanged(order, nil)
            _ -> {:error, {:rule, "Approval diagnostic retry used a different tool name"}}
          end
        end
      end)

    with {:ok, nil} <- result, do: :ok
  end

  def get_request(scope, item_id, id, params) do
    runner_command(scope, item_id, nil, fn scope, order, item ->
      with {:ok, params} <- ApprovalSession.parse_query_run(params),
           {:ok, session} <- Input.parse(params, @session_fields),
           :ok <- ApprovalSession.verify(scope, order, item, session),
           {:ok, request} <- runner_request(item, id, session) do
        unchanged(order, project(request, item))
      end
    end)
  end

  def close_request(scope, item_id, id, attrs) do
    runner_command(scope, item_id, "approval_request_closed", fn scope, order, item ->
      with {:ok, session} <- Input.parse(attrs, @session_fields),
           :ok <- ApprovalSession.verify(scope, order, item, session),
           {:ok, request} <- runner_request(item, id, session) do
        if request.state == "waiting" do
          request =
            request
            |> Ecto.Changeset.change(
              state: "closed",
              closed_at: DateTime.utc_now(),
              close_reason: "callback_lost"
            )
            |> Repo.update!()

          {:ok, order, project(request, item), [item], detail(request)}
        else
          unchanged(order, project(request, item))
        end
      end
    end)
  end

  def wake_revision(scope, item_id) do
    with :ok <- require_kind(scope, :runner),
         {:ok, item} <- item(scope, item_id),
         :ok <- Access.supplier(scope, item) do
      {:ok, History.approval_revision(item.id)}
    end
  end

  # Runs after Wanted has been recomputed, under the order lock.
  def close_ended(order, value, events) do
    changes =
      Map.new(
        for {_kind, item, attrs} <- events,
            Item.final?(item) or attrs[:approval_run_ended],
            do: {item.id, item}
      )

    if map_size(changes) == 0 do
      {value, []}
    else
      root = Repo.get!(Item, order.root_item_id)

      items =
        if Item.final?(root) do
          order
          |> ApprovalSession.owned_items()
          |> Repo.all()
          |> Enum.reduce(changes, &Map.put(&2, &1.id, &1))
          |> Map.values()
        else
          Map.values(changes)
        end

      retire_ended(items, root, value, events)
    end
  end

  defp retire_ended(items, root, value, events) do
    run_fences = MapSet.new(for {_, item, %{approval_run_ended: true}} <- events, do: item.id)

    {reasons, value} =
      Enum.reduce(items, {%{}, value}, fn item, {reasons, value} ->
        run_ended? = MapSet.member?(run_fences, item.id)

        reason =
          cond do
            Item.final?(root) -> "order_ended"
            Item.final?(item) -> "item_ended"
            run_ended? -> "run_ended"
          end

        value =
          if run_ended? or ApprovalSession.current(item) do
            updated = ApprovalSession.advance(item)
            update_session_projection(value, updated)
          else
            value
          end

        {Map.put(reasons, item.id, {item, reason}), value}
      end)

    {value, closure_events(reasons)}
  end

  defp update_session_projection(%{id: id, session: _} = value, %{id: id, session: session}),
    do: %{value | session: session}

  defp update_session_projection(value, _item), do: value

  def revoke_runner_token(scope, item_id, token_id) do
    outermost? = not Repo.in_transaction?()

    result =
      Transaction.run(scope, nil, fn ->
        with {:ok, item} <- item(scope, item_id),
             {:ok, order} <- Transaction.lock(item.order_id),
             {:ok, item} <- item(scope, item_id),
             {:ok, token} <- Accounts.delete_runner_token(token_id) do
          {:ok, order, token, retire_token(item, token_id)}
        end
      end)

    with {:ok, token} <- result do
      if outermost?, do: Accounts.notify_token_revoked(token.id)
      {:ok, token}
    end
  end

  defp retire_token(item, token_id) do
    case ApprovalSession.current(item) do
      %{token_id: ^token_id} ->
        ApprovalSession.advance(item)
        closure_events(%{item.id => {item, "session_lost"}})

      _ ->
        []
    end
  end

  defp close_waiting(order, item, value, reason) do
    {:ok, order, value, closure_events(%{item.id => {item, reason}})}
  end

  defp closure_events(reasons) do
    now = DateTime.utc_now()

    reasons
    |> Enum.group_by(fn {_id, {_item, reason}} -> reason end, fn {id, _} -> id end)
    |> Enum.flat_map(fn {reason, ids} ->
      {_, closed} =
        from(request in ApprovalRequest.waiting(),
          where: request.item_id in ^ids,
          select: request
        )
        |> Repo.update_all(set: [state: "closed", closed_at: now, close_reason: reason])

      closed
    end)
    |> Enum.sort_by(& &1.id)
    |> Enum.map(fn request ->
      {item, _reason} = Map.fetch!(reasons, request.item_id)
      {"approval_request_closed", item, detail(request)}
    end)
  end

  defp require_kind(%{kind: kind}, kind), do: :ok
  defp require_kind(_scope, _kind), do: {:error, :forbidden}

  defp runner_command(scope, item_id, kind, command) do
    with :ok <- require_kind(scope, :runner) do
      Transaction.item(scope, item_id, kind, fn scope, order, item ->
        with :ok <- Access.supplier(scope, item), do: command.(scope, order, item)
      end)
    end
  end

  defp unchanged(order, value), do: {:ok, order, value, []}

  defp detail(%{id: id, attempt: attempt, close_reason: nil}),
    do: %{approval_request_id: id, attempt: attempt}

  defp detail(%{id: id, attempt: attempt, close_reason: reason}),
    do: %{approval_request_id: id, attempt: attempt, close_reason: reason}

  defp person_requests(query, scope) do
    query =
      from request in query,
        join: item in Item,
        on: item.id == request.item_id,
        join: order in Order,
        on: order.id == item.order_id

    if scope.role == :owner do
      query
    else
      where(
        query,
        [_, _, order],
        coalesce(order.customer_id, order.submitted_by_user_id) ==
          type(^scope.subject_id, :binary_id)
      )
    end
  end

  defp with_station(query) do
    from [request, item, _order] in query,
      join: station in Station,
      on: station.id == item.station_id,
      select: %{id: request.id, request: request, item: item, station: station.name}
  end

  defp person_request(scope, id) do
    with {:ok, id} <- Input.parse_id(id),
         joined when not is_nil(joined) <-
           ApprovalRequest
           |> person_requests(scope)
           |> with_station()
           |> where([request], request.id == ^id)
           |> Repo.one() do
      {:ok, joined}
    else
      _ -> {:error, :not_found}
    end
  end

  defp runner_request(item, id, session) do
    with {:ok, id} <- Input.parse_id(id),
         %ApprovalRequest{} = request <-
           Repo.get_by(ApprovalRequest,
             id: id,
             item_id: item.id,
             runner_session_id: session.runner_session_id,
             run: session.run
           ) do
      {:ok, request}
    else
      _ -> {:error, :not_found}
    end
  end

  defp project(request, item),
    do: ApprovalRequest.project(request, item, Repo.get!(Station, item.station_id).name)

  defp project_joined(%{request: request, item: item, station: station}),
    do: ApprovalRequest.project(request, item, station)

  defp require_waiting(%{state: "waiting"}), do: :ok

  defp require_waiting(%{state: "answered"}),
    do: {:error, {:rule, "ApprovalRequest was already answered"}}

  defp require_waiting(%{state: "closed", close_reason: reason}),
    do: {:error, {:rule, "ApprovalRequest closed: #{String.replace(reason, "_", " ")}"}}

  defp offered_action(request, attrs) do
    action = if is_map(attrs), do: attrs["action"]

    if action in request.offered_actions,
      do: {:ok, action},
      else: Input.invalid(:action, "must be one of: #{Enum.join(request.offered_actions, ", ")}")
  end

  # JSON text supports arbitrary JSON values, including escaped NUL characters.
  defp encode_arguments(arguments) do
    case Jason.encode(arguments) do
      {:ok, encoded} -> {:ok, encoded}
      {:error, _} -> Input.invalid(:arguments, "must be a JSON value")
    end
  end
end
