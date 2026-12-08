defmodule MataraWeb.NeedsYouCount do
  @moduledoc false

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [attach_hook: 4, connected?: 1]

  alias Matara.Work.Evented
  alias MataraWeb.OrdersLive

  def on_mount(:default, _params, _session, socket) do
    socket =
      if connected?(socket) and match?(%{kind: :person}, socket.assigns.current_scope) do
        # OrdersLive already subscribes to refresh its Work Order list.
        unless socket.view == OrdersLive, do: Evented.subscribe_work_orders()

        attach_hook(socket, :needs_you_count, :handle_info, &handle_info/2)
      else
        socket
      end

    {:cont, refresh(socket)}
  end

  defp handle_info(:work_orders_changed, %{view: OrdersLive} = socket),
    do: {:cont, refresh(socket)}

  defp handle_info(:work_orders_changed, socket), do: {:halt, refresh(socket)}

  defp handle_info(_message, socket), do: {:cont, socket}

  defp refresh(socket) do
    assign(
      socket,
      :needs_you_count,
      Evented.needs_you_work_order_count(socket.assigns.current_scope)
    )
  end
end
