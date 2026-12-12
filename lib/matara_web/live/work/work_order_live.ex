defmodule MataraWeb.Work.WorkOrderLive do
  @moduledoc false
  use MataraWeb, :live_view

  alias Matara.CrossContext
  alias Matara.Work
  alias MataraWeb.Components.Layouts.PageContainer
  alias MataraWeb.OrderNotFoundError
  alias MataraWeb.Work.WorkOrderLive.Components.Gantt
  alias MataraWeb.Work.WorkOrderLive.Components.Layout
  alias MataraWeb.Work.WorkOrderLive.Components.NeedsYou
  alias MataraWeb.Work.WorkOrderLive.Components.Outcome
  alias MataraWeb.Work.WorkOrderLive.Components.Request
  alias MataraWeb.Work.WorkOrderLive.Components.Summary
  alias MataraWeb.Work.WorkOrderLive.Components.WorkItemDetails
  alias MataraWeb.Work.WorkOrderLive.Data

  @tick to_timeout(second: 30)

  @impl true
  def mount(_params, _session, socket) do
    socket =
      assign(socket,
        order_id: nil,
        drafts: %{},
        errors: %{},
        cancelling?: false,
        changing_budget?: false,
        answered: %{}
      )

    {:ok, attach_hook(socket, :refuse_onlookers, :handle_event, &refuse_onlookers/3)}
  end

  @impl true
  def handle_params(%{"id" => id} = params, _uri, socket) do
    socket = assign(socket, order_id: id, selected_id: params["item"])

    case read(socket) do
      {:ok, slices} -> {:noreply, socket |> assign_slices(slices) |> follow()}
      {:error, _reason} -> raise OrderNotFoundError
    end
  end

  @impl true
  def handle_event("draft_answer", %{"ask_id" => id, "answer" => text}, socket) do
    {:noreply,
     assign(socket,
       drafts: Map.put(socket.assigns.drafts, id, text),
       errors: Map.delete(socket.assigns.errors, id)
     )}
  end

  def handle_event("answer_ask", %{"ask_id" => id, "answer" => text}, socket) do
    socket = assign(socket, drafts: Map.put(socket.assigns.drafts, id, text))

    if String.trim(text) == "" do
      {:noreply, put_error(socket, id, "Write an answer before sending it.")}
    else
      {:noreply, answer(socket, id, text)}
    end
  end

  def handle_event("draft_budget", %{"budget" => text}, socket) do
    {:noreply,
     assign(socket,
       drafts: Map.put(socket.assigns.drafts, "budget", text),
       errors: Map.delete(socket.assigns.errors, "budget")
     )}
  end

  def handle_event("draft_reject", %{"reason" => text}, socket) do
    {:noreply,
     assign(socket,
       drafts: Map.put(socket.assigns.drafts, "reject", text),
       errors: Map.delete(socket.assigns.errors, "reject")
     )}
  end

  def handle_event("reject_delivery", %{"reason" => text}, socket) do
    socket = assign(socket, drafts: Map.put(socket.assigns.drafts, "reject", text))

    if String.trim(text) == "" do
      {:noreply, put_error(socket, "reject", "Say what should change before rejecting it.")}
    else
      {:noreply, decide(socket, "reject", %{"reason" => text}, "reject")}
    end
  end

  def handle_event("accept_delivery", _params, socket),
    do: {:noreply, decide(socket, "accept", %{}, "accept")}

  def handle_event("raise_budget", %{"budget" => text}, socket) do
    {:noreply, raise_budget(socket, text)}
  end

  def handle_event("draft_amend", params, socket) do
    {:noreply,
     socket
     |> put_amend_drafts(params)
     |> assign(errors: Map.delete(socket.assigns.errors, "amend"))}
  end

  def handle_event("amend_request", %{"reply" => reply} = params, socket) do
    socket = put_amend_drafts(socket, params)

    if String.trim(reply) == "" do
      {:noreply, put_error(socket, "amend", "Write a reply before sending it back.")}
    else
      {:noreply, amend(socket, reply, params)}
    end
  end

  def handle_event("start_change_budget", _params, socket) do
    if socket.assigns.summary.ended_at,
      do: {:noreply, socket},
      else: {:noreply, assign(socket, changing_budget?: true)}
  end

  def handle_event("keep_budget", _params, socket) do
    {:noreply,
     assign(socket,
       changing_budget?: false,
       drafts: Map.delete(socket.assigns.drafts, "budget"),
       errors: Map.delete(socket.assigns.errors, "budget")
     )}
  end

  def handle_event("start_cancel", _params, socket) do
    if socket.assigns.summary.ended_at,
      do: {:noreply, socket},
      else: {:noreply, assign(socket, cancelling?: true)}
  end

  def handle_event("keep_work_order", _params, socket) do
    {:noreply,
     assign(socket,
       cancelling?: false,
       drafts: Map.delete(socket.assigns.drafts, "cancel"),
       errors: Map.delete(socket.assigns.errors, "cancel")
     )}
  end

  def handle_event("draft_cancel", %{"reason" => text}, socket) do
    {:noreply,
     assign(socket,
       drafts: Map.put(socket.assigns.drafts, "cancel", text),
       errors: Map.delete(socket.assigns.errors, "cancel")
     )}
  end

  def handle_event("cancel_work_order", %{"reason" => text}, socket) do
    {:noreply, cancel(socket, text)}
  end

  @impl true
  def handle_info({:work_order_history, _order_id}, socket), do: {:noreply, refresh(socket)}

  def handle_info(:tick, socket) do
    socket = refresh(socket)
    {:noreply, schedule_tick(socket)}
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

  defp answer(socket, id, text) do
    scope = socket.assigns.current_scope
    card = Enum.find(socket.assigns.needs_you.asks, &(&1.id == id and is_nil(&1.answer)))

    with %{} <- card,
         {:ok, _ask} <- Work.answer_ask(scope, id, %{"answer" => text}) do
      answered = Map.put(socket.assigns.answered, id, %{card: card, answer: text, seq: nil})

      socket
      |> assign(
        answered: answered,
        drafts: Map.delete(socket.assigns.drafts, id),
        errors: Map.delete(socket.assigns.errors, id)
      )
      |> refresh()
    else
      {:error, {:forbidden, message}} -> put_error(socket, id, message)
      _ -> put_error(socket, id, "The answer could not be sent. Please try again.")
    end
  end

  defp decide(socket, action, attrs, key) do
    with %{} <- socket.assigns.needs_you.delivery,
         {:ok, _item} <-
           CrossContext.act_on_item(
             socket.assigns.current_scope,
             socket.assigns.summary.root_item_id,
             action,
             attrs
           ) do
      socket
      |> assign(
        drafts: Map.delete(socket.assigns.drafts, "reject"),
        errors: Map.drop(socket.assigns.errors, ["accept", "reject"])
      )
      |> refresh()
    else
      {:error, {:forbidden, message}} -> put_error(socket, key, message)
      _ -> put_error(socket, key, "That could not be sent. Please try again.")
    end
  end

  defp put_amend_drafts(socket, params) do
    drafts =
      for {field, key} <- [
            {"reply", "amend_reply"},
            {"title", "amend_title"},
            {"request", "amend_request"}
          ],
          Map.has_key?(params, field),
          reduce: socket.assigns.drafts do
        drafts -> Map.put(drafts, key, params[field])
      end

    assign(socket, drafts: drafts)
  end

  defp amend(socket, reply, params) do
    pushed_back = socket.assigns.needs_you.pushed_back

    attrs =
      %{"reply" => reply}
      |> put_edit("title", params["title"], pushed_back && pushed_back.title)
      |> put_edit("request", params["request"], pushed_back && pushed_back.request)

    with %{} <- pushed_back,
         {:ok, _item} <-
           CrossContext.act_on_item(
             socket.assigns.current_scope,
             socket.assigns.summary.root_item_id,
             "amend",
             attrs
           ) do
      socket
      |> assign(
        drafts: Map.drop(socket.assigns.drafts, ["amend_reply", "amend_title", "amend_request"]),
        errors: Map.delete(socket.assigns.errors, "amend")
      )
      |> refresh()
    else
      {:error, {:forbidden, message}} -> put_error(socket, "amend", message)
      _ -> put_error(socket, "amend", "That could not be sent. Please try again.")
    end
  end

  defp put_edit(attrs, field, value, current) do
    if is_binary(value) and String.trim(value) != "" and value != current,
      do: Map.put(attrs, field, value),
      else: attrs
  end

  defp cancel(socket, text) do
    attrs = if String.trim(text) == "", do: %{}, else: %{"reason" => text}

    case CrossContext.act_on_item(
           socket.assigns.current_scope,
           socket.assigns.summary.root_item_id,
           "cancel",
           attrs
         ) do
      {:ok, _item} ->
        socket
        |> assign(
          cancelling?: false,
          drafts: Map.delete(socket.assigns.drafts, "cancel"),
          errors: Map.delete(socket.assigns.errors, "cancel")
        )
        |> refresh()

      {:error, {:forbidden, message}} ->
        put_error(socket, "cancel", message)

      _ ->
        put_error(socket, "cancel", "The Work Order could not be cancelled. Please try again.")
    end
  end

  defp raise_budget(socket, text) do
    socket = assign(socket, drafts: Map.put(socket.assigns.drafts, "budget", text))
    summary = socket.assigns.summary

    with nil <- summary.ended_at,
         {:ok, nano} <- parse_budget(text, summary.spent_nano),
         {:ok, _item} <-
           CrossContext.act_on_item(
             socket.assigns.current_scope,
             summary.root_item_id,
             "change_budget",
             %{"delta_nano" => nano - summary.budget_nano}
           ) do
      socket
      |> assign(changing_budget?: false)
      |> assign(drafts: Map.delete(socket.assigns.drafts, "budget"))
      |> assign(errors: Map.delete(socket.assigns.errors, "budget"))
      |> refresh()
    else
      {:invalid, message} -> put_error(socket, "budget", message)
      {:error, {:forbidden, message}} -> put_error(socket, "budget", message)
      _ -> put_error(socket, "budget", "The budget could not be changed. Please try again.")
    end
  end

  defp parse_budget(text, spent_nano) do
    case Matara.Money.parse(text, "The new budget") do
      {:ok, nano} when nano > spent_nano ->
        {:ok, nano}

      {:ok, _nano} ->
        {:invalid,
         "The new budget must be above #{Matara.Money.format(spent_nano)}, what is spent."}

      {:error, message} ->
        {:invalid, message}
    end
  end

  defp put_error(socket, id, message),
    do: assign(socket, errors: Map.put(socket.assigns.errors, id, message))

  defp assign_slices(socket, slices) do
    answered = settle(socket.assigns.answered, slices.needs_you.last_seq)
    open_ids = MapSet.new(slices.needs_you.asks, & &1.id)

    kept =
      for {id, %{card: card, answer: text}} <- answered, not MapSet.member?(open_ids, id) do
        %{card | answer: text}
      end

    needs_you = %{slices.needs_you | asks: Data.NeedsYou.sort(slices.needs_you.asks ++ kept)}

    socket
    |> assign(slices)
    |> assign(needs_you: needs_you, answered: answered, page_title: slices.summary.title)
  end

  defp settle(answered, last_seq) do
    for {id, entry} <- answered,
        is_nil(entry.seq) or entry.seq >= last_seq,
        into: %{},
        do: {id, %{entry | seq: entry.seq || last_seq}}
  end

  defp follow(%{assigns: %{following?: true}} = socket), do: socket

  defp follow(socket) do
    if connected?(socket) do
      CrossContext.subscribe_history(socket.assigns.current_scope, socket.assigns.order_id)
      socket |> assign(following?: true) |> schedule_tick()
    else
      assign(socket, following?: false)
    end
  end

  defp schedule_tick(socket) do
    if socket.assigns.gantt.ended_at, do: socket, else: tick_later(socket)
  end

  defp tick_later(socket) do
    Process.send_after(self(), :tick, @tick)
    socket
  end

  defp refresh(socket) do
    case read(socket) do
      {:ok, slices} -> assign_slices(socket, slices)
      {:error, _reason} -> socket
    end
  end

  defp read(%{assigns: assigns}),
    do: Data.Read.read(assigns.current_scope, assigns.order_id, assigns.selected_id)
end
