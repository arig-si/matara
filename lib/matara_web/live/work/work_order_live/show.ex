defmodule MataraWeb.Work.WorkOrderLive.Show do
  @moduledoc """
  The Work Order page of the new UI, at a development route until it takes over the real
  one. It shows the summary, its actions, what needs you, the outcome, the request, the
  timeline and, for the Work Item the URL names, a drawer with its details.
  """

  use MataraWeb, :live_view

  alias Matara.CrossContext
  alias Matara.Money
  alias Matara.Work
  alias MataraWeb.Markdown
  alias MataraWeb.Moment
  alias MataraWeb.OrderNotFoundError
  alias MataraWeb.Work.WorkOrderLive.AnsweredAsks
  alias MataraWeb.Work.WorkOrderLive.Data.Gantt
  alias MataraWeb.Work.WorkOrderLive.Data.NeedsYou
  alias MataraWeb.Work.WorkOrderLive.Data.Outcome
  alias MataraWeb.Work.WorkOrderLive.Data.Request
  alias MataraWeb.Work.WorkOrderLive.Data.Source
  alias MataraWeb.Work.WorkOrderLive.Data.Summary
  alias MataraWeb.Work.WorkOrderLive.Data.WorkItem
  alias MataraWeb.Work.WorkOrderLive.Format

  @tick to_timeout(second: 30)

  @impl true
  def mount(_params, _session, socket) do
    socket =
      assign(socket,
        order_id: nil,
        item_id: nil,
        dialog: nil,
        error: nil,
        following?: false,
        answered: %{},
        card_errors: %{}
      )

    {:ok, attach_hook(socket, :refuse_onlookers, :handle_event, &refuse_onlookers/3)}
  end

  @impl true
  def handle_params(%{"id" => id} = params, _uri, socket) do
    socket = assign(socket, order_id: id, item_id: params["item"])

    case read(socket) do
      {:ok, read} -> {:noreply, socket |> assign_summary(read) |> follow()}
      {:error, _reason} -> raise OrderNotFoundError
    end
  end

  @impl true
  def handle_event("open_dialog", %{"name" => name}, socket) when name in ["cancel", "budget"] do
    if socket.assigns.summary.ended_at,
      do: {:noreply, socket},
      else: {:noreply, assign(socket, dialog: name, error: nil)}
  end

  def handle_event("answer_ask", %{"ask_id" => id, "answer" => text}, socket) do
    cond do
      Map.has_key?(socket.assigns.answered, id) ->
        {:reply, %{sent: true}, socket}

      String.trim(text) == "" ->
        {:reply, %{sent: false}, put_card_error(socket, id, "Write an answer before sending it.")}

      true ->
        socket = answer(socket, id, text)
        {:reply, %{sent: Map.has_key?(socket.assigns.answered, id)}, socket}
    end
  end

  def handle_event("clear_ask_error", %{"ask_id" => id}, socket) do
    socket = assign(socket, card_errors: Map.delete(socket.assigns.card_errors, id))

    {:noreply, assign_needs(socket)}
  end

  def handle_event("accept_delivery", _params, socket),
    do: decide(socket, :delivery, "accept", %{})

  def handle_event("reject_delivery", %{"reason" => reason}, socket) do
    if String.trim(reason) == "" do
      message = "Say what should change before rejecting it."
      {:reply, %{sent: false}, put_decision_error(socket, :delivery, "reject", message)}
    else
      decide(socket, :delivery, "reject", %{"reason" => reason})
    end
  end

  def handle_event("clear_reject_error", _params, socket) do
    key = decision_error_key(socket, :delivery, "reject")
    socket = assign(socket, card_errors: Map.delete(socket.assigns.card_errors, key))

    {:noreply, assign_needs(socket)}
  end

  def handle_event("amend_request", %{"reply" => reply} = params, socket) do
    if String.trim(reply) == "" do
      message = "Write a reply before sending it back."
      {:reply, %{sent: false}, put_decision_error(socket, :pushed_back, "amend", message)}
    else
      decide(socket, :pushed_back, "amend", amendment(socket.assigns.needs.pushed_back, params))
    end
  end

  def handle_event("clear_amend_error", _params, socket) do
    key = decision_error_key(socket, :pushed_back, "amend")
    socket = assign(socket, card_errors: Map.delete(socket.assigns.card_errors, key))

    {:noreply, assign_needs(socket)}
  end

  def handle_event("close_dialog", _params, socket),
    do: {:noreply, assign(socket, dialog: nil, error: nil)}

  def handle_event("clear_error", _params, socket), do: {:noreply, assign(socket, error: nil)}

  def handle_event("cancel_work_order", %{"reason" => reason}, socket) do
    attrs = if String.trim(reason) == "", do: %{}, else: %{"reason" => reason}

    case act(socket, "cancel", attrs) do
      {:ok, _item} ->
        {:noreply, socket |> assign(dialog: nil, error: nil) |> refresh()}

      {:error, {:forbidden, message}} ->
        {:noreply, assign(socket, error: message)}

      _ ->
        {:noreply,
         assign(socket, error: "The Work Order could not be cancelled. Please try again.")}
    end
  end

  def handle_event("change_budget", %{"budget" => text}, socket) do
    summary = socket.assigns.summary

    with nil <- summary.ended_at,
         {:ok, nano} <- parse_budget(text, summary.spent_nano),
         {:ok, _item} <-
           act(socket, "change_budget", %{"delta_nano" => nano - summary.budget_nano}) do
      {:noreply, socket |> assign(dialog: nil, error: nil) |> refresh()}
    else
      {:invalid, message} ->
        {:noreply, assign(socket, error: message)}

      {:error, {:forbidden, message}} ->
        {:noreply, assign(socket, error: message)}

      _ ->
        {:noreply, assign(socket, error: "The budget could not be changed. Please try again.")}
    end
  end

  @impl true
  def handle_info({:work_order_history, _order_id}, socket), do: {:noreply, refresh(socket)}

  def handle_info(:tick, socket), do: {:noreply, socket |> refresh() |> tick_later()}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.shell flash={@flash} socket={@socket} section={:orders}>
      <LiveSvelte.svelte
        name="OrderSummary"
        id="order-summary"
        props={
          %{
            order: @order,
            timeline: @timeline,
            needsYou: @needs_you,
            outcome: @outcome,
            request: @request,
            item: @item,
            dialog: @dialog,
            error: @error
          }
        }
        socket={@socket}
      />
    </Layouts.shell>
    """
  end

  defp refuse_onlookers(_event, _params, socket) do
    %{current_scope: scope, summary: summary} = socket.assigns
    root = %{id: summary.root_item_id, parent_id: nil}

    if Bodyguard.permit?(Work, :change_budget, scope, root) do
      {:cont, socket}
    else
      {:halt,
       socket
       |> put_flash(:error, "You can look at this Work Order but you cannot act on it.")
       |> refresh()}
    end
  end

  defp act(socket, action, attrs) do
    %{current_scope: scope, summary: summary} = socket.assigns

    CrossContext.act_on_item(scope, summary.root_item_id, action, attrs)
  end

  defp answer(socket, id, text) do
    %{current_scope: scope, needs: needs} = socket.assigns
    card = Enum.find(needs.asks, &(&1.id == id and is_nil(&1.answer)))

    with %{} <- card,
         {:ok, _ask} <- Work.answer_ask(scope, id, %{"answer" => text}) do
      answered = Map.put(socket.assigns.answered, id, %{card: card, answer: text})

      socket
      |> assign(answered: answered, card_errors: Map.delete(socket.assigns.card_errors, id))
      |> refresh()
    else
      {:error, {:forbidden, message}} -> put_card_error(socket, id, message)
      _ -> put_card_error(socket, id, "The answer could not be sent. Please try again.")
    end
  end

  defp amendment(nil, %{"reply" => reply}), do: %{"reply" => reply}

  defp amendment(pushed_back, %{"reply" => reply} = params) do
    %{"reply" => reply}
    |> put_edit("title", params["title"], pushed_back.title)
    |> put_edit("request", params["request"], pushed_back.request)
  end

  defp put_edit(attrs, field, value, current) do
    if is_binary(value) and String.trim(value) != "" and value != current,
      do: Map.put(attrs, field, value),
      else: attrs
  end

  defp decide(socket, card, action, attrs) do
    with %{} <- socket.assigns.needs[card],
         {:ok, _item} <- act(socket, action, attrs) do
      errors = Map.reject(socket.assigns.card_errors, &match?({{_, _}, _}, &1))

      {:reply, %{sent: true}, socket |> assign(card_errors: errors) |> refresh()}
    else
      nil ->
        {:reply, %{sent: false}, socket}

      {:error, {:forbidden, message}} ->
        {:reply, %{sent: false}, put_decision_error(socket, card, action, message)}

      _ ->
        message = "That could not be sent. Please try again."
        {:reply, %{sent: false}, put_decision_error(socket, card, action, message)}
    end
  end

  defp put_decision_error(socket, card, action, message),
    do: put_card_error(socket, decision_error_key(socket, card, action), message)

  defp decision_error_key(socket, card, action),
    do: {action, decision_number(card, socket.assigns.needs[card])}

  defp decision_number(_card, nil), do: nil
  defp decision_number(:delivery, delivery), do: delivery.attempt
  defp decision_number(:pushed_back, pushed_back), do: pushed_back.round

  defp put_card_error(socket, id, message) do
    socket
    |> assign(card_errors: Map.put(socket.assigns.card_errors, id, message))
    |> assign_needs()
  end

  defp parse_budget(text, spent_nano) do
    case Money.parse(text, "The new budget") do
      {:ok, nano} when nano > spent_nano ->
        {:ok, nano}

      {:ok, _nano} ->
        {:invalid, "The new budget must be above #{Money.format(spent_nano)}, what is spent."}

      {:error, message} ->
        {:invalid, message}
    end
  end

  defp read(%{assigns: %{current_scope: scope, order_id: id, item_id: item_id}}) do
    with {:ok, source} <- Source.load(scope, id, item_id) do
      {:ok,
       %{
         summary: Summary.build(source),
         submitted_at: hd(source.events).at,
         gantt: Gantt.build(source),
         work_item: WorkItem.build(source),
         needs_you: NeedsYou.build(source),
         answered_at: answered_at(source.events),
         outcome: Outcome.build(source),
         request: Request.build(source)
       }}
    end
  end

  defp answered_at(events) do
    for %{kind: "ask_answered", detail: %{"ask_id" => id}, seq: seq} <- events,
        into: %{},
        do: {id, seq}
  end

  defp refresh(socket) do
    case read(socket) do
      {:ok, read} -> assign_summary(socket, read)
      {:error, _reason} -> close_dialog(socket)
    end
  end

  defp assign_summary(socket, %{summary: summary} = read) do
    socket =
      socket
      |> assign(
        summary: summary,
        order: props(summary, read.submitted_at, socket.assigns.order_id),
        timeline: timeline(read.gantt),
        item: item(read.work_item),
        page_title: summary.title
      )
      |> keep_answered(read.needs_you, read.answered_at)
      |> assign(outcome: outcome(read.outcome), request: request(read.request))
      |> assign_needs()

    if actionable?(summary), do: socket, else: close_dialog(socket)
  end

  defp keep_answered(socket, needs, answered_at) do
    {answered, needs} = AnsweredAsks.keep(socket.assigns.answered, needs, answered_at)

    assign(socket, answered: answered, needs: needs)
  end

  defp assign_needs(socket) do
    %{summary: summary, needs: needs, card_errors: errors} = socket.assigns

    assign(socket, needs_you: needs_you(summary, needs, errors))
  end

  defp close_dialog(socket), do: assign(socket, dialog: nil, error: nil)

  defp actionable?(summary), do: summary.actionable? and is_nil(summary.ended_at)

  defp follow(%{assigns: %{following?: true}} = socket), do: socket

  defp follow(socket) do
    if connected?(socket) do
      CrossContext.subscribe_history(socket.assigns.current_scope, socket.assigns.order_id)
      socket |> assign(following?: true) |> tick_later()
    else
      socket
    end
  end

  defp tick_later(socket) do
    if !socket.assigns.summary.ended_at, do: Process.send_after(self(), :tick, @tick)
    socket
  end

  defp props(summary, submitted_at, order_id) do
    phase = summary.phase
    now = DateTime.utc_now()

    %{
      title: summary.title,
      floor: %{name: summary.floor_name, href: "/dev/floors/#{summary.floor_id}"},
      submission: submission(summary),
      submitted: Moment.props(submitted_at, now),
      step: %{current: phase.label, next: phase.next, number: phase.step, total: phase.steps},
      state: %{
        label: if(phase.duration, do: "#{phase.label} for", else: phase.label),
        duration: phase.duration,
        ended: Moment.props(summary.ended_at, now),
        note: phase.detail
      },
      spent: Money.format(summary.spent_nano),
      budget: Money.format(summary.budget_nano),
      percentSpent: min(100, div(max(summary.spent_nano, 0) * 100, max(1, summary.budget_nano))),
      overBudget: !!summary.paused_at,
      items: %{
        done: summary.items.done,
        total: summary.items.total,
        now: if(summary.items.now != [], do: Enum.join(summary.items.now, ", "))
      },
      actionable: actionable?(summary),
      href: "/dev/orders/#{order_id}",
      ordersHref: "/dev/orders"
    }
  end

  defp needs_you(%{actionable?: false}, _needs, _errors), do: nil
  defp needs_you(%{ended_at: %DateTime{}}, _needs, _errors), do: nil

  defp needs_you(_summary, needs, errors) do
    now = DateTime.utc_now()

    %{
      asks:
        for ask <- needs.asks do
          %{
            id: ask.id,
            station: ask.station,
            asked: Moment.props(ask.asked_at, now),
            textSanitizedHtml: sanitized_html(ask.text),
            stoppedTitle: ask.stopped_title,
            answerSanitizedHtml: sanitized_html(ask.answer),
            error: errors[ask.id]
          }
        end,
      outOfBudget: out_of_budget(needs.out_of_budget, now),
      delivery: delivery(needs.delivery, errors, now),
      pushedBack: pushed_back(needs.pushed_back, errors, now)
    }
  end

  defp out_of_budget(nil, _now), do: nil

  defp out_of_budget(budget, now) do
    %{
      spent: Money.format(budget.spent_nano),
      budget: Money.format(budget.budget_nano),
      paused: Moment.props(budget.paused_at, now),
      stopped: budget.stopped
    }
  end

  defp delivery(nil, _errors, _now), do: nil

  defp delivery(delivery, errors, now) do
    %{
      station: delivery.station,
      attempt: delivery.attempt,
      returned: Moment.props(delivery.returned_at, now),
      acceptError: errors[{"accept", delivery.attempt}],
      rejectError: errors[{"reject", delivery.attempt}]
    }
  end

  defp pushed_back(nil, _errors, _now), do: nil

  defp pushed_back(round, errors, now) do
    %{
      station: round.station,
      pushed: Moment.props(round.at, now),
      round: round.round,
      rounds: round.rounds,
      textSanitizedHtml: sanitized_html(round.text || ""),
      title: round.title,
      request: round.request || "",
      error: errors[{"amend", round.round}]
    }
  end

  defp outcome(outcome) do
    now = DateTime.utc_now()

    %{
      status: outcome.status,
      attempt: outcome.attempt,
      delivered: Moment.props(outcome.delivered_at, now),
      decided: Moment.props(outcome.decided_at, now),
      resultSanitizedHtml: sanitized_html(outcome.result),
      attachments: outcome.attachments,
      cancelReason: outcome.cancel_reason,
      rejected:
        for delivery <- outcome.rejected do
          %{
            attempt: delivery.attempt,
            delivered: Moment.props(delivery.at, now),
            decided: Moment.props(delivery.decision.at, now),
            resultSanitizedHtml: sanitized_html(delivery.result),
            reason: delivery.decision.reason
          }
        end
    }
  end

  defp request(request) do
    now = DateTime.utc_now()

    %{
      requestSanitizedHtml: sanitized_html(request.text),
      understandingSanitizedHtml: sanitized_html(request.understanding),
      rounds:
        for round <- request.rounds do
          %{
            round: round.round,
            rounds: round.rounds,
            pushed: Moment.props(round.at, now),
            textSanitizedHtml: sanitized_html(round.text || ""),
            replied: Moment.props(round.reply.at, now),
            replySanitizedHtml: sanitized_html(round.reply.text || "")
          }
        end
    }
  end

  defp item(nil), do: nil

  defp item(item) do
    now = DateTime.utc_now()

    %{
      id: item.id,
      title: item.title,
      state: item.state,
      station: item.station,
      blocker: blocker(item.blocker, now),
      took: Format.duration(item.took_seconds),
      worked: Format.duration(item.worked_seconds),
      waitedToStart: Format.duration(item.waited_to_start_seconds),
      waitedForReview: Format.duration(item.waited_for_review_seconds),
      spent: Money.format(item.spent_nano),
      budget: Money.format(item.budget_nano),
      outOfBudget: item.state == "paused",
      requestSanitizedHtml: sanitized_html(item.request),
      resultSanitizedHtml: sanitized_html(item.result),
      attachments: item.attachments,
      returnedAttachments: item.returned_attachments,
      happenings:
        for {happening, index} <- Enum.with_index(item.happenings) do
          %{
            id: index,
            heading: heading(happening),
            at: Moment.props(happening.at, now),
            sanitizedHtml: sanitized_html(happening.text)
          }
        end,
      transcriptHref: ~p"/items/#{item.id}/transcript"
    }
  end

  defp blocker(nil, _now), do: nil

  defp blocker(blocker, now),
    do: %{since: Moment.props(blocker.since, now), reason: blocker.kind, detail: blocker.detail}

  defp sanitized_html(nil), do: nil
  defp sanitized_html(markdown), do: Markdown.to_html(markdown)

  defp heading(%{kind: :asked, by: by, to: to}), do: "#{by || "Someone"} asked #{to || "someone"}"
  defp heading(%{kind: :answered, by: by}), do: "#{by || "Someone"} answered"
  defp heading(%{kind: :closed, by: by}), do: "#{by || "Someone"} closed the Ask unanswered"
  defp heading(%{kind: :send_back, by: by}), do: "#{by || "Someone"} sent it back"

  defp timeline(%{shown?: false}), do: nil

  defp timeline(gantt) do
    %{
      startedAt: unix_ms(gantt.started_at),
      now: unix_ms(gantt.now),
      rootStates: Enum.flat_map(gantt.work_items, &root_states/1),
      items: Enum.map(gantt.work_items, &timeline_item/1)
    }
  end

  defp root_states(%{root?: true, states: states}),
    do: for(s <- states, do: Map.put(interval(s.from, s.to), :state, s.state))

  defp root_states(_item), do: []

  defp timeline_item(item) do
    %{
      id: item.id,
      title: item.title,
      station: item.station,
      root: item.root?,
      blocked: item.blocked?,
      startedAt: unix_ms(item.started_at),
      endedAt: unix_ms(item.ended_at),
      pausedAt: unix_ms(item.paused_at),
      blockedAt: unix_ms(item.blocked_at),
      inWork: in_work(item.states),
      working: for(w <- item.working, do: interval(w.from, w.to)),
      needsYou: for({from, to} <- item.needs_you, do: interval(from, to)),
      blocks: for(b <- item.blocks, do: interval(b.from, b.to))
    }
  end

  defp in_work([]), do: nil

  defp in_work(states), do: for(%{state: "in_work"} = s <- states, do: interval(s.from, s.to))

  defp interval(from, to), do: %{from: unix_ms(from), to: unix_ms(to)}

  defp unix_ms(%DateTime{} = at), do: DateTime.to_unix(at, :millisecond)
  defp unix_ms(_none), do: nil

  defp submission(summary) do
    [
      summary.first_sentence,
      "Revision #{summary.revision}",
      "submitted by #{summary.submitted_by}"
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end
end
