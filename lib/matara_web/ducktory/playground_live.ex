defmodule MataraWeb.Ducktory.PlaygroundLive do
  @moduledoc """
  Development page for the Ducktory design system. The work orders are sample data.
  """

  use MataraWeb, :live_view

  @work_orders [
    %{
      id: "WO-1042",
      name: "Restock pond-side snack bar",
      assignee: "Dana",
      status: "in_progress"
    },
    %{id: "WO-1043", name: "Replace reed filters, tank B", assignee: "Omri", status: "open"},
    %{id: "WO-1039", name: "Quack-proof the meeting room", assignee: "Lior", status: "done"},
    %{id: "WO-1037", name: "Order 400 rubber ducks", assignee: "Dana", status: "cancelled"}
  ]

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, page_title: "Playground", work_orders: @work_orders, events: [])}
  end

  @impl true
  def handle_event("complete", %{"id" => id}, socket),
    do: {:noreply, update_status(socket, "complete", id, "done")}

  def handle_event("cancel", %{"id" => id}, socket),
    do: {:noreply, update_status(socket, "cancel", id, "cancelled")}

  @impl true
  def render(assigns) do
    ~H"""
    <LiveSvelte.svelte
      name="Playground"
      props={%{workOrders: @work_orders, events: @events}}
      socket={@socket}
    />
    """
  end

  defp update_status(socket, event, id, status) do
    socket
    |> update(:work_orders, fn orders ->
      Enum.map(orders, fn
        %{id: ^id} = order -> %{order | status: status}
        order -> order
      end)
    end)
    |> update(:events, &["#{event} #{id}" | &1])
  end
end
