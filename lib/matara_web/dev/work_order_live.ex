defmodule MataraWeb.Dev.WorkOrderLive do
  use MataraWeb, :live_view

  alias Matara.Access.Scope
  alias Matara.Work
  alias MataraWeb.OrderNotFoundError
  alias MataraWeb.WorkOrderPage.{Layout, NeedsYou, Outcome, Read, Request, Summary, Gantt}
  alias MataraWeb.WorkOrderPage.WorkItemDetails

  @tick :timer.seconds(30)

  @impl true
  def mount(_params, _session, socket) do
    scope = %Scope{kind: :person, role: :owner, subject_id: Ecto.UUID.generate()}
    {:ok, assign(socket, page_title: "Work Order", dev_scope: scope, order_id: nil)}
  end

  @impl true
  def handle_params(%{"id" => id} = params, _uri, socket) do
    socket = assign(socket, order_id: id, selected_id: params["item"])

    case read(socket) do
      {:ok, slices} -> {:noreply, socket |> assign(slices) |> follow()}
      {:error, _reason} -> raise OrderNotFoundError
    end
  end

  @impl true
  def handle_info({:history_changed, _order_id}, socket), do: {:noreply, refresh(socket)}

  def handle_info(:tick, socket) do
    socket = refresh(socket)
    {:noreply, schedule_tick(socket)}
  end

  defp follow(%{assigns: %{following?: true}} = socket), do: socket

  defp follow(socket) do
    if connected?(socket) do
      Work.subscribe_history(socket.assigns.dev_scope, socket.assigns.order_id)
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
      {:ok, slices} -> assign(socket, slices)
      {:error, _reason} -> socket
    end
  end

  defp read(%{assigns: assigns}),
    do: Read.read(assigns.dev_scope, assigns.order_id, assigns.selected_id)
end
