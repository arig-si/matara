defmodule MataraWeb.Work.WorkOrderLive.Show do
  @moduledoc """
  The Work Order page. It shows the summary, its actions, the outcome, the request, the
  timeline and, for the Work Item the URL names, a drawer with its details.
  """

  use MataraWeb, :live_view

  alias Matara.CrossContext
  alias Matara.Money
  alias Matara.Planning
  alias Matara.Planning.WorkPlan
  alias Matara.Timesheets
  alias Matara.Timesheets.Timesheet
  alias Matara.Work
  alias MataraWeb.Markdown
  alias MataraWeb.Moment
  alias MataraWeb.Work.WorkOrderLive.Data.Gantt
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
        work_order: nil,
        source: nil,
        timesheets: nil,
        work_plans: nil,
        item_id: nil,
        dialog: nil,
        error: nil,
        following?: false
      )

    {:ok, attach_hook(socket, :refuse_onlookers, :handle_event, &refuse_onlookers/3)}
  end

  @impl true
  def handle_params(%{"id" => id} = params, _uri, socket) do
    work_order = Work.get_work_order!(socket.assigns.current_scope, id)
    socket = assign(socket, item_id: params["item"])

    socket = socket |> follow_timesheets(work_order) |> follow_work_plans(work_order)

    {:noreply, socket |> assign_read(work_order) |> follow()}
  end

  @impl true
  def handle_event("open_dialog", %{"name" => name}, socket) when name in ["cancel", "budget"] do
    if socket.assigns.summary.ended_at,
      do: {:noreply, socket},
      else: {:noreply, assign(socket, dialog: name, error: nil)}
  end

  def handle_event("close_dialog", _params, socket),
    do: {:noreply, assign(socket, dialog: nil, error: nil)}

  def handle_event("clear_error", _params, socket), do: {:noreply, assign(socket, error: nil)}

  def handle_event("cancel_work_order", %{"reason" => reason}, socket) do
    attrs = if String.trim(reason) == "", do: %{}, else: %{"reason" => reason}

    case act(socket, "cancel", attrs) do
      {:ok, _item} ->
        {:noreply, socket |> assign(dialog: nil, error: nil) |> refresh()}

      {:error, {reason, message}} when reason in [:forbidden, :rule] ->
        {:noreply, assign(socket, error: message)}
    end
  end

  def handle_event("change_budget", %{"budget" => text}, socket) do
    summary = socket.assigns.summary

    with {:ok, nano} <- parse_budget(text, summary.spent_nano),
         delta = nano - summary.budget_nano,
         {:ok, _item} <-
           if(delta == 0,
             do: {:ok, nil},
             else: act(socket, "change_budget", %{"delta_nano" => delta})
           ) do
      {:noreply, socket |> assign(dialog: nil, error: nil) |> refresh()}
    else
      {:invalid, message} ->
        {:noreply, assign(socket, error: message)}

      {:error, {reason, message}} when reason in [:forbidden, :rule] ->
        {:noreply, assign(socket, error: message)}
    end
  end

  @impl true
  def handle_info({:work_order_history, _order_id}, socket), do: {:noreply, refresh(socket)}

  def handle_info({:updated, %Timesheet{} = timesheet}, socket) do
    %{timesheets: timesheets} = socket.assigns
    held = timesheets[timesheet.work_item_id]

    if held && held.version >= timesheet.version do
      {:noreply, socket}
    else
      timesheets =
        Map.put(timesheets, timesheet.work_item_id, Timesheets.preload(timesheet))

      {:noreply, socket |> assign(timesheets: timesheets) |> assign_from_timesheets()}
    end
  end

  def handle_info({:updated, %WorkPlan{} = work_plan}, socket) do
    %{work_plans: work_plans} = socket.assigns
    held = work_plans[work_plan.work_item_id]

    if held && held.lock_version >= work_plan.lock_version do
      {:noreply, socket}
    else
      work_plans = Map.put(work_plans, work_plan.work_item_id, Planning.preload(work_plan))

      {:noreply, socket |> assign(work_plans: work_plans) |> assign_timeline()}
    end
  end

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
    %{current_scope: scope, work_order: work_order} = socket.assigns
    root = %{id: work_order.root_work_item_id, parent_id: nil}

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
    %{current_scope: scope, work_order: work_order} = socket.assigns

    CrossContext.act_on_item(scope, work_order.root_work_item_id, action, attrs)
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

  defp assign_read(socket, work_order) do
    scope = socket.assigns.current_scope
    source = Source.load(scope, work_order, socket.assigns.item_id)

    socket =
      socket
      |> assign(work_order: work_order, source: source)
      |> assign(outcome: outcome(Outcome.build(source)), request: request(Request.build(source)))
      |> assign_from_timesheets()

    if actionable?(socket.assigns.summary), do: socket, else: close_dialog(socket)
  end

  defp assign_from_timesheets(socket) do
    %{work_order: work_order, timesheets: timesheets, source: source} = socket.assigns
    source = Source.put_timesheets(source, Map.values(timesheets))
    summary = Summary.build(source)

    socket
    |> assign(
      summary: summary,
      order: props(summary, hd(source.events).at, work_order.id),
      item: item(WorkItem.build(source)),
      page_title: summary.title
    )
    |> assign_timeline()
  end

  defp assign_timeline(socket) do
    %{work_order: work_order, timesheets: timesheets, work_plans: work_plans, source: source} =
      socket.assigns

    assign(socket,
      timeline: Gantt.build(work_order, timesheets, work_plans, source.station_names)
    )
  end

  defp refresh(socket) do
    work_order = Work.get_work_order!(socket.assigns.current_scope, socket.assigns.work_order.id)
    assign_read(socket, work_order)
  end

  defp close_dialog(socket), do: assign(socket, dialog: nil, error: nil)

  defp actionable?(summary), do: summary.actionable? and is_nil(summary.ended_at)

  defp follow_timesheets(%{assigns: %{timesheets: nil}} = socket, work_order) do
    scope = socket.assigns.current_scope
    if connected?(socket), do: :ok = Timesheets.subscribe_timesheets(scope, work_order)
    {:ok, timesheets} = Timesheets.list_timesheets(scope, work_order)

    assign(socket,
      timesheets: timesheets |> Timesheets.preload() |> Map.new(&{&1.work_item_id, &1})
    )
  end

  defp follow_timesheets(socket, _work_order), do: socket

  defp follow_work_plans(%{assigns: %{work_plans: nil}} = socket, work_order) do
    scope = socket.assigns.current_scope
    if connected?(socket), do: :ok = Planning.subscribe_work_plans(scope, work_order)
    work_plans = Planning.list_work_plans(scope, work_order)

    assign(socket, work_plans: Map.new(work_plans, &{&1.work_item_id, &1}))
  end

  defp follow_work_plans(socket, _work_order), do: socket

  defp follow(%{assigns: %{following?: true}} = socket), do: socket

  defp follow(socket) do
    if connected?(socket) do
      Work.subscribe_history(socket.assigns.current_scope, socket.assigns.work_order.id)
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
      floor: %{name: summary.floor_name, href: ~p"/floors/#{summary.floor_id}"},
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
      href: ~p"/orders/#{order_id}",
      ordersHref: ~p"/orders"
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
      worker: item.worker_state && to_string(item.worker_state),
      worked: if(item.turns == 0, do: "not yet", else: Format.duration(item.worked_seconds)),
      turns: item.turns,
      waitedToStart: Format.duration(item.waited_to_start_seconds),
      waitedForWorkbench:
        item.waited_for_workbench_seconds && Format.duration(item.waited_for_workbench_seconds),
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
        end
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

  defp heading(%{kind: :worker_assigned}), do: "A Worker was assigned"
  defp heading(%{kind: :worker_started}), do: "The Worker started working"
  defp heading(%{kind: :worker_gone}), do: "The Worker is gone"

  defp heading(%{kind: :workbench_wait, open?: true, seconds: seconds}),
    do: "Waiting for a Workbench for #{Format.duration(seconds)}"

  defp heading(%{kind: :workbench_wait, seconds: seconds}),
    do: "Waited #{Format.duration(seconds)} for a Workbench"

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
