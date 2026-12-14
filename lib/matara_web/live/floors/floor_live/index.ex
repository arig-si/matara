defmodule MataraWeb.Floors.FloorLive.Index do
  @moduledoc """
  The Floors list of the new UI, at a development route until it takes over the real
  one.
  """

  use MataraWeb, :live_view

  alias Matara.CrossContext
  alias Matara.Floors
  alias MataraWeb.Moment

  @page_size 50

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Floors.subscribe()
      CrossContext.subscribe_orders()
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

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.shell flash={@flash} socket={@socket} section={:floors}>
      <LiveSvelte.svelte
        name="Floors"
        id="floors"
        props={%{floors: @floors, more: @more?}}
        socket={@socket}
      />
    </Layouts.shell>
    """
  end

  defp load(socket) do
    %{current_scope: scope, limit: limit} = socket.assigns

    {:ok, %{data: floors, more?: more?}} = CrossContext.list_floor_rows(scope, limit)
    now = DateTime.utc_now()

    assign(socket, floors: Enum.map(floors, &row(&1, now)), more?: more?)
  end

  defp row(floor, now) do
    %{
      id: to_string(floor.id),
      href: "/dev/floors/#{floor.id}",
      name: floor.name,
      defaultRevision: floor.default_revision_number,
      revisions: floor.revision_count,
      stations: floor.station_count,
      open: floor.open,
      needsYou: floor.needs_you,
      lastSubmitted: Moment.props(floor.last_submitted_at, now)
    }
  end
end
