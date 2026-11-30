defmodule MataraWeb.OrdersLive do
  use MataraWeb, :live_view

  alias Matara.{History, Work}
  alias MataraWeb.Components.{Card, Table}
  alias MataraWeb.PageRange
  import MataraWeb.WorkComponents, only: [load_more: 1, state_badge: 1, usd: 1]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: History.subscribe_orders()

    {:ok,
     socket
     |> assign(page_title: "Work Orders", orders: nil)
     |> stream(:orders, [])
     |> load()}
  end

  @impl true
  def handle_info(:orders_changed, socket), do: {:noreply, load(socket)}

  @impl true
  def handle_event("more", _params, %{assigns: %{orders: nil}} = socket), do: {:noreply, socket}
  def handle_event("more", _params, socket), do: {:noreply, load(socket, true)}

  defp load(socket, more? \\ false) do
    %{current_scope: scope, orders: previous} = socket.assigns

    case PageRange.load(previous, more?, &Work.list_orders(scope, &1)) do
      {:ok, orders} ->
        socket =
          if Phoenix.Flash.get(socket.assigns.flash, :error) == "Work Orders unavailable",
            do: clear_flash(socket, :error),
            else: socket

        socket
        |> assign(orders: orders)
        |> PageRange.stream_rows(:orders, previous, orders, & &1.id)

      {:error, _} ->
        socket
        |> assign(:orders, nil)
        |> stream(:orders, [], reset: true)
        |> put_flash(:error, "Work Orders unavailable")
    end
  end
end
