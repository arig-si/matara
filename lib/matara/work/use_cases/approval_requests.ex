defmodule Matara.Work.UseCases.ApprovalRequests do
  import Ecto.Query
  import Matara.Input, only: [parse_input: 2, parse_input: 3]
  import Matara.Revisions, only: [stations: 0]
  import Matara.Work.ApprovalClosing, only: [approval_event_detail: 1]
  import Matara.Work.ApprovalRequest, only: [project: 3]
  import Matara.Work.ApprovalSession, only: [verify: 4]
  import Matara.Work.Item, only: [is_supplier: 2]
  import Matara.Work.Queries.ApprovalRequests, only: [answerable_by: 2]

  alias Matara.{History, Input, Page, Repo}
  alias Matara.Access.Scope
  alias Matara.Work.{ApprovalRequest, ApprovalSession, Queries, Transaction}

  @session_fields [run: :integer, runner_session_id: :id]

  def list_approval_requests(scope, page) do
    with :ok <- authorize(scope, :list_approval_requests),
         {:ok, filters} <- parse_input(page, [work_order_id: :id], [:work_order_id]) do
      query = waiting_for_person(scope, filters[:work_order_id])
      Page.paginate(with_station(query), :id, page, &project_joined/1)
    end
  end

  def list_approval_signals(%{kind: :person} = scope, order_id, page) do
    query =
      from [request, item, _order] in waiting_for_person(scope, order_id),
        join: station in ^stations(),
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

    Page.paginate(query, :id, page, fn request ->
      request
      |> Map.delete(:id)
      |> Map.put(:approval_request_id, request.id)
      |> Map.put(:raised_at, DateTime.to_iso8601(request.raised_at))
    end)
  end

  defp waiting_for_person(scope, order_id) do
    query = answerable_by(ApprovalRequest.waiting(), scope)

    if order_id,
      do: where(query, [_, item], item.order_id == ^order_id),
      else: query
  end

  def get_approval_request(scope, id) do
    with :ok <- authorize(scope, :get_approval_request),
         {:ok, joined} <- person_request(scope, id) do
      {:ok, project_joined(joined)}
    end
  end

  def answer_approval_request(scope, id, attrs) do
    Transaction.run(scope, "approval_request_answered", fn ->
      with :ok <- authorize(scope, :answer_approval_request),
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

        {:ok, order, project(answered, item, station), [item], approval_event_detail(answered)}
      end
    end)
  end

  def needs_you_order_count(scope) do
    with :ok <- authorize(scope, :needs_you_order_count) do
      approvals =
        ApprovalRequest.waiting()
        |> answerable_by(scope)
        |> select([_, item], %{order_id: item.order_id})

      orders = Queries.Asks.open_orders(scope) |> union(^approvals)
      Repo.one(from order in subquery(orders), select: count())
    else
      _ -> 0
    end
  end

  def raise_approval_request(scope, item_id, attrs) do
    result =
      runner_command(scope, item_id, "approval_request_raised", :raise_approval_request, fn scope,
                                                                                            order,
                                                                                            item ->
        rules =
          @session_fields ++
            [
              request_id: :id,
              tool_name: :nonempty_string,
              title: :nonempty_string,
              reason: :string
            ]

        with {:ok, fields} <- parse_input(attrs, rules, [:reason]),
             :ok <- verify(scope, order, item, fields),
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

              {:ok, order, {:created, project(request, item)}, [item],
               approval_event_detail(request)}

            request ->
              if ApprovalRequest.same_payload?(request, fields, attrs["arguments"]),
                do: unchanged(order, {:existing, project(request, item)}),
                else: {:error, {:rule, "ApprovalRequest retry used a different payload"}}
          end
        end
      end)

    with {:ok, {status, request}} <- result, do: {:ok, status, request}
  end

  def record_approval_diagnostic(scope, item_id, request_id, attrs) do
    result =
      runner_command(
        scope,
        item_id,
        "approval_untranslatable",
        :record_approval_diagnostic,
        fn scope, order, item ->
          with {:ok, %{tool_name: tool_name} = fields} <-
                 parse_input(attrs, @session_fields ++ [tool_name: :nonempty_string]),
               :ok <- verify(scope, order, item, fields) do
            case History.approval_diagnostic_tool(item.id, request_id) do
              nil -> {:ok, order, nil, [item], %{request_id: request_id, tool_name: tool_name}}
              ^tool_name -> unchanged(order, nil)
              _ -> {:error, {:rule, "Approval diagnostic retry used a different tool name"}}
            end
          end
        end
      )

    with {:ok, nil} <- result, do: :ok
  end

  def get_runner_approval_request(scope, item_id, id, params) do
    runner_command(scope, item_id, nil, :get_runner_approval_request, fn scope, order, item ->
      with {:ok, params} <- ApprovalSession.parse_query_run(params),
           {:ok, session} <- parse_input(params, @session_fields),
           :ok <- verify(scope, order, item, session),
           {:ok, request} <- runner_request(item, id, session) do
        unchanged(order, project(request, item))
      end
    end)
  end

  def close_approval_request(scope, item_id, id, attrs) do
    runner_command(scope, item_id, "approval_request_closed", :close_approval_request, fn scope,
                                                                                          order,
                                                                                          item ->
      with {:ok, session} <- parse_input(attrs, @session_fields),
           :ok <- verify(scope, order, item, session),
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

          {:ok, order, project(request, item), [item], approval_event_detail(request)}
        else
          unchanged(order, project(request, item))
        end
      end
    end)
  end

  defp runner_command(scope, item_id, kind, action, command) do
    with :ok <- authorize(scope, action) do
      Transaction.run_on_item(scope, item_id, kind, fn scope, order, item ->
        with :ok <- authorize(scope, action, item), do: command.(scope, order, item)
      end)
    end
  end

  defp unchanged(order, value), do: {:ok, order, value, []}

  defp with_station(query) do
    from [request, item, _order] in query,
      join: station in ^stations(),
      on: station.id == item.station_id,
      select: %{id: request.id, request: request, item: item, station: station.name}
  end

  defp person_request(scope, id) do
    with {:ok, id} <- Input.parse_uuid(id),
         joined when not is_nil(joined) <-
           ApprovalRequest
           |> answerable_by(scope)
           |> with_station()
           |> where([request], request.id == ^id)
           |> Repo.one() do
      {:ok, joined}
    else
      _ -> {:error, :not_found}
    end
  end

  defp runner_request(item, id, session) do
    with {:ok, id} <- Input.parse_uuid(id),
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
    do: project(request, item, Repo.get!(stations(), item.station_id).name)

  defp project_joined(%{request: request, item: item, station: station}),
    do: project(request, item, station)

  defp require_waiting(%{state: "waiting"}), do: :ok

  defp require_waiting(%{state: "answered"}),
    do: {:error, {:rule, "ApprovalRequest was already answered"}}

  defp require_waiting(%{state: "closed", close_reason: reason}),
    do: {:error, {:rule, "ApprovalRequest closed: #{String.replace(reason, "_", " ")}"}}

  defp offered_action(request, attrs) do
    action = if is_map(attrs), do: attrs["action"]

    if action in request.offered_actions,
      do: {:ok, action},
      else:
        Input.invalid_input(
          :action,
          "must be one of: #{Enum.join(request.offered_actions, ", ")}"
        )
  end

  defp encode_arguments(arguments) do
    case Jason.encode(arguments) do
      {:ok, encoded} -> {:ok, encoded}
      {:error, _} -> Input.invalid_input(:arguments, "must be a JSON value")
    end
  end

  defp authorize(%Scope{kind: :person}, :list_approval_requests), do: :ok
  defp authorize(%Scope{kind: :person}, :get_approval_request), do: :ok
  defp authorize(%Scope{kind: :person}, :answer_approval_request), do: :ok
  defp authorize(%Scope{kind: :person}, :needs_you_order_count), do: :ok
  defp authorize(%Scope{kind: :runner}, :raise_approval_request), do: :ok
  defp authorize(%Scope{kind: :runner}, :record_approval_diagnostic), do: :ok
  defp authorize(%Scope{kind: :runner}, :get_runner_approval_request), do: :ok
  defp authorize(%Scope{kind: :runner}, :close_approval_request), do: :ok
  defp authorize(_scope, _action), do: {:error, :forbidden}

  defp authorize(scope, :raise_approval_request, item) when is_supplier(scope, item), do: :ok
  defp authorize(scope, :record_approval_diagnostic, item) when is_supplier(scope, item), do: :ok
  defp authorize(scope, :get_runner_approval_request, item) when is_supplier(scope, item), do: :ok
  defp authorize(scope, :close_approval_request, item) when is_supplier(scope, item), do: :ok
  defp authorize(_scope, _action, _item), do: {:error, :forbidden}
end
