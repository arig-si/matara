defmodule MataraWeb.Dev.WorkOrderLive do
  use MataraWeb, :live_view

  alias Matara.Access.Scope
  alias MataraWeb.OrderNotFoundError
  alias MataraWeb.WorkOrderPage.{Layout, NeedsYou, Outcome, Read, Request, Summary, Gantt}
  alias MataraWeb.WorkOrderPage.WorkItemDetails

  @impl true
  def mount(_params, _session, socket) do
    scope = %Scope{kind: :person, role: :owner, subject_id: Ecto.UUID.generate()}
    {:ok, assign(socket, page_title: "Work Order", dev_scope: scope)}
  end

  @impl true
  def handle_params(%{"id" => id} = params, _uri, socket) do
    case Read.read(socket.assigns.dev_scope, id, params["item"]) do
      {:ok, slices} -> {:noreply, socket |> assign(slices) |> assign(order_id: id)}
      {:error, _reason} -> raise OrderNotFoundError
    end
  end
end
