defmodule MataraWeb.Floors.FloorsLive do
  @moduledoc false
  use MataraWeb, :live_view

  import MataraWeb.WorkComponents, only: [load_more: 1]

  alias Matara.CrossContext
  alias Matara.Floors
  alias Matara.Work
  alias MataraWeb.Components.Layouts.ListPage
  alias MataraWeb.Components.MishkaTable
  alias MataraWeb.Components.Molecules.ListTable
  alias MataraWeb.Floors.FloorsLive.Components.Cells

  @page_size 50

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Floors.subscribe()
      Work.subscribe_work_orders()
    end

    {:ok, socket |> assign(page_title: "Floors", limit: @page_size) |> load()}
  end

  @impl true
  def handle_info(message, socket) when message in [:floors_changed, :work_orders_changed],
    do: {:noreply, load(socket)}

  @impl true
  def handle_event("more", _params, socket) do
    socket =
      if socket.assigns.more?,
        do: socket |> update(:limit, &(&1 + @page_size)) |> load(),
        else: socket

    {:noreply, socket}
  end

  defp load(socket) do
    %{current_scope: scope, limit: limit} = socket.assigns

    {:ok, %{data: rows, more?: more?}} = CrossContext.list_floor_rows(scope, limit)
    assign(socket, rows: rows, more?: more?, now: DateTime.utc_now())
  end
end
