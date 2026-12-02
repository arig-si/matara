defmodule MataraWeb.Mcp.CustomerSnapshot do
  @moduledoc false

  import Ecto.Query

  alias Matara.{Repo, Work}
  alias Matara.Accounts.Scope
  alias Matara.Floors.Station
  alias Matara.History.Event
  alias Matara.Work.{Access, Approvals, Page, Question}
  alias MataraWeb.Mcp.CustomerTrouble

  @categories ~w(needs_you trouble state_change)
  @state_needs %{"in_review" => "review", "pushed_back" => "push_back", "paused" => "budget"}
  @signal_states ~w(pushed_back paused in_review accepted cancelled)
  @root_fields ~w(id station_id attempt profile commitment result returned_attempt push_back_count held_detail)a
  @approval_fields ~w(id attempt run state raised_at tool_name title reason offered_actions)a

  def get(scope, %{"work_order_id" => id} = args) do
    read_snapshot(fn ->
      with {:ok, scope, order} <- scoped_order(scope, id),
           {:ok, root} <- fetch_root(scope, order, @root_fields ++ [:state, :held_kind]),
           {:ok, questions} <- question_page(scope, order, args),
           {:ok, approvals} <- approval_page(scope, order, args),
           {:ok, trouble} <-
             CustomerTrouble.page(order_items(scope, order), page(args, "trouble")) do
        {:ok,
         Map.merge(order, %{
           work_order_id: order.id,
           root: Map.take(root, @root_fields),
           needs_you: %{
             questions: questions,
             approval_requests: approvals,
             root: root_needs(scope, root, root_events(scope, order))
           },
           trouble: trouble
         })}
      end
    end)
  end

  def wait(scope, %{"work_order_id" => id} = args) do
    read_snapshot(fn ->
      with {:ok, scope, order} <- scoped_order(scope, id) do
        on = Map.get(args, "on", @categories)

        after_seq =
          root_events(scope, order)
          |> state_entries()
          |> latest(:seq)

        {:wait,
         %{
           work_order_id: order.id,
           timeout_seconds: Map.get(args, "timeout_seconds", 300),
           on: Enum.filter(@categories, &(&1 in on)),
           after_seq: after_seq || 0
         }}
      end
    end)
  end

  def evaluate(scope, spec, deadline_reached?) do
    read_snapshot(fn ->
      with {:ok, scope, order} <- scoped_order(scope, spec.work_order_id),
           {:ok, root} <- fetch_root(scope, order, [:id, :state, :held_kind]) do
        cutoff = if deadline_reached?, do: spec.deadline_at
        candidate = read_candidate(scope, order, root, spec, cutoff)
        decide(order.id, root, candidate, deadline_reached?)
      end
    end)
  end

  def authorize_result(scope, id, payload) do
    read_snapshot(fn ->
      with {:ok, scope, order} <- scoped_order(scope, id) do
        authorize_signal(scope, order.id, payload)
      end
    end)
  end

  defp authorize_signal(scope, order_id, %{signal: %{approval_request_id: id}}),
    do: authorize_approval(scope, order_id, id)

  defp authorize_signal(scope, order_id, %{"signal" => %{"approval_request_id" => id}}),
    do: authorize_approval(scope, order_id, id)

  defp authorize_signal(_scope, _order_id, _payload), do: :ok

  defp authorize_approval(scope, order_id, id) do
    case Work.get_approval_request(scope, id) do
      {:ok, %{work_order_id: ^order_id}} -> :ok
      {:ok, _other_order} -> {:error, :not_found}
      {:error, _} = error -> error
    end
  end

  defp scoped_order(scope, id) do
    with {:ok, scope} <- Access.refresh(scope),
         :ok <- if(scope.kind == :person, do: :ok, else: {:error, :forbidden}),
         {:ok, order} <- Work.get_order(scope, id) do
      {:ok, scope, order}
    end
  end

  defp read_snapshot(read) do
    cond do
      Repo.in_transaction?() ->
        read.()

      Repo.config()[:pool] == Ecto.Adapters.SQL.Sandbox ->
        # A Sandbox checkout already owns the transaction.
        read.()

      true ->
        {:ok, result} =
          Repo.transaction(fn ->
            Repo.query!("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ")
            read.()
          end)

        result
    end
  end

  defp order_items(scope, order),
    do: where(Access.items(scope), [item], item.order_id == ^order.id)

  defp root_item(scope, order),
    do: where(order_items(scope, order), [item], item.id == ^order.root_item_id)

  defp fetch_root(scope, order, fields) do
    case Repo.one(select(root_item(scope, order), [item], map(item, ^fields))) do
      nil -> {:error, :not_found}
      root -> {:ok, root}
    end
  end

  defp root_events(scope, order) do
    readable = select(root_item(scope, order), [item], item.id)

    from event in Event,
      where: event.order_id == ^order.id and event.item_id in subquery(readable)
  end

  defp page(args, collection) do
    %{"limit" => Map.get(args, "limit", 50), "after" => args[collection <> "_after"]}
  end

  defp questions(scope, order) do
    {:ok, query} =
      Question.filter(scope, order.id, %{"state" => "open", "addressed_to" => "me"})

    from question in query, as: :question
  end

  defp question_page(scope, order, args) do
    Page.list(questions(scope, order), :id, page(args, "questions"), fn question ->
      Map.merge(Question.project(question), %{kind: "question", question_id: question.id})
    end)
  end

  defp approval_page(scope, order, args) do
    query =
      from [request, item, _order] in Approvals.waiting_for_person(scope, order.id),
        join: station in Station,
        on: station.id == item.station_id,
        select:
          merge(map(request, ^@approval_fields), %{
            work_order_id: item.order_id,
            work_item_id: item.id,
            station_id: station.id,
            station_name: station.name,
            kind: "approval_request",
            approval_request_id: request.id
          })

    Page.list(query, :id, page(args, "approvals"), &Function.identity/1)
  end

  defp root_needs(scope, root, events) do
    if Scope.member?(scope) do
      state =
        case state_need(root) do
          %{kind: "push_back"} = signal ->
            push_back = where(events, [event], event.kind == "pushed_back")
            detail = latest(push_back, :detail) || %{}

            Map.merge(signal, %{
              reasons: detail["reasons"],
              rounds: detail["rounds"],
              round: Map.get(detail, "round", root.push_back_count)
            })

          signal ->
            signal
        end

      hold = if signal = hold_need(root), do: Map.put(signal, :held_detail, root.held_detail)
      Enum.reject([state, hold], &is_nil/1)
    else
      []
    end
  end

  defp state_need(root) do
    if kind = @state_needs[root.state], do: %{kind: kind, work_item_id: root.id}
  end

  defp hold_need(root) do
    if root.held_kind && not Work.Item.final?(root) do
      %{kind: "hold", work_item_id: root.id, held_kind: root.held_kind}
    end
  end

  defp read_candidate(scope, order, root, spec, cutoff) do
    on = Enum.map(spec.on, &to_string/1)

    candidate(on, "needs_you", fn -> action_signal(scope, order, root, cutoff) end) ||
      candidate(on, "trouble", fn -> CustomerTrouble.signal(order_items(scope, order), cutoff) end) ||
      candidate(on, "state_change", fn ->
        state_signal(root_events(scope, order), root, spec, cutoff)
      end)
  end

  defp candidate(on, reason, read) do
    if reason in on do
      if signal = read.(), do: {reason, signal}
    end
  end

  defp action_signal(scope, order, root, cutoff) do
    question_signal(scope, order, cutoff) ||
      approval_signal(scope, order, cutoff) ||
      root_signal(scope, order, root, cutoff)
  end

  defp question_signal(scope, order, cutoff) do
    query = questions(scope, order)

    query =
      if cutoff do
        from question in query,
          where:
            exists(
              from event in Event,
                where:
                  event.order_id == ^order.id and event.item_id == parent_as(:question).item_id and
                    event.kind == "question_asked" and event.at <= ^cutoff and
                    fragment("?->>'question_id' = ?::text", event.detail, parent_as(:question).id),
                select: 1
            )
      else
        query
      end

    Repo.one(
      from question in query,
        order_by: question.id,
        limit: 1,
        select: %{
          kind: "question",
          question_id: question.id,
          work_item_id: question.item_id,
          text: question.text
        }
    )
  end

  defp approval_signal(scope, order, cutoff) do
    query = Approvals.waiting_for_person(scope, order.id)
    query = if cutoff, do: where(query, [request], request.raised_at <= ^cutoff), else: query

    Repo.one(
      from request in query,
        order_by: request.id,
        limit: 1,
        select: %{
          kind: "approval_request",
          approval_request_id: request.id,
          work_item_id: request.item_id
        }
    )
  end

  defp root_signal(scope, order, root, cutoff) do
    if Scope.member?(scope) do
      timely_state_need(scope, order, root, cutoff) ||
        timely_hold_need(scope, order, root, cutoff)
    end
  end

  defp timely_state_need(scope, order, root, cutoff) do
    if signal = state_need(root) do
      if timely_entry?(root_events(scope, order), root.state, cutoff), do: signal
    end
  end

  defp timely_hold_need(scope, order, root, cutoff) do
    if signal = hold_need(root) do
      if is_nil(cutoff) or CustomerTrouble.timely_hold?(root_item(scope, order), cutoff),
        do: signal
    end
  end

  defp state_signal(events, root, spec, cutoff) do
    Repo.one(
      from event in events,
        where:
          event.seq > ^spec.after_seq and event.from_state == "in_work" and
            event.to_state != "in_work" and event.at <= ^spec.deadline_at,
        order_by: event.seq,
        limit: 1,
        select: %{
          kind: "left_in_work",
          work_item_id: event.item_id,
          from_state: event.from_state,
          to_state: event.to_state,
          seq: event.seq
        }
    ) ||
      if root.state in @signal_states and timely_entry?(events, root.state, cutoff) do
        %{kind: "root_state", work_item_id: root.id, state: root.state}
      end
  end

  defp timely_entry?(_events, _state, nil), do: true

  defp timely_entry?(events, state, cutoff) do
    case events |> state_entries() |> where([event], event.to_state == ^state) |> latest(:at) do
      nil -> false
      at -> DateTime.compare(at, cutoff) != :gt
    end
  end

  defp latest(query, field) do
    Repo.one(
      from event in query,
        order_by: [desc: event.seq],
        limit: 1,
        select: field(event, ^field)
    )
  end

  defp state_entries(query) do
    where(
      query,
      [event],
      not is_nil(event.to_state) and
        fragment("? IS DISTINCT FROM ?", event.from_state, event.to_state)
    )
  end

  defp decide(order_id, root, {reason, signal}, _deadline_reached?),
    do: result(order_id, root, reason, signal)

  defp decide(order_id, root, nil, true), do: result(order_id, root, "timeout", nil)
  defp decide(_order_id, _root, nil, false), do: :pending

  defp result(order_id, root, reason, signal) do
    {:ok,
     %{
       work_order_id: order_id,
       root_item_id: root.id,
       state: root.state,
       reason: reason,
       signal: signal
     }}
  end
end
