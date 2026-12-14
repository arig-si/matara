defmodule MataraWeb.Work.WorkOrderLive.Index do
  @moduledoc """
  The Work Orders list.
  """

  use MataraWeb, :live_view

  alias Matara.CrossContext
  alias Matara.Money
  alias MataraWeb.Moment

  @page_size 50
  @sections %{0 => "needs-you", 1 => "other-open", 2 => "ended"}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: CrossContext.subscribe_orders()

    {:ok, socket |> assign(page_title: "Work Orders", limit: @page_size) |> load()}
  end

  @impl true
  def handle_info(:work_orders_changed, socket), do: {:noreply, load(socket)}

  @impl true
  def handle_event("more", _params, socket) do
    socket =
      if socket.assigns.more?,
        do: socket |> update(:limit, &(&1 + @page_size)) |> load(),
        else: socket

    {:noreply, socket}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.shell flash={@flash} socket={@socket} section={:orders}>
      <LiveSvelte.svelte
        name="Orders"
        id="orders"
        props={%{orders: @orders, more: @more?}}
        socket={@socket}
      />
    </Layouts.shell>
    """
  end

  defp load(socket) do
    %{current_scope: scope, limit: limit} = socket.assigns

    {:ok, %{data: orders, more?: more?}} = CrossContext.list_screen_orders(scope, limit)
    now = DateTime.utc_now()

    assign(socket, orders: Enum.map(orders, &row(&1, now)), more?: more?)
  end

  defp display_state(%{state: state, blocked: true}) when state in ["in_handoff", "in_work"],
    do: "blocked"

  defp display_state(order), do: order.state

  defp row(order, now) do
    %{
      id: to_string(order.id),
      href: ~p"/orders/#{order.id}",
      title: order.title,
      floorName: order.floor_name,
      state: display_state(order),
      section: Map.fetch!(@sections, order.section),
      askCount: order.ask_count,
      approvalCount: order.approval_count,
      created: Moment.props(order.created_at, now),
      ended: Moment.props(order.ended_at, now),
      spent: Money.format(order.spent_nano),
      budget: Money.format(order.budget_nano)
    }
  end
end
