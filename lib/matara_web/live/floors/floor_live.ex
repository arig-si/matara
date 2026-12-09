defmodule MataraWeb.Floors.FloorLive do
  use MataraWeb, :live_view

  alias Matara.{Floors, Work}
  alias MataraWeb.Components.Layouts.PageContainer
  alias MataraWeb.Floors.{FloorNotFoundError, RevisionNotFoundError}
  alias MataraWeb.Floors.FloorLive.Data

  alias MataraWeb.Floors.FloorLive.Components.{Layout, RevisionCard, Summary}

  @page_size 20

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Floors.subscribe()
      Work.subscribe_work_orders()
    end

    {:ok, assign(socket, floor_id: nil, number: nil, limit: @page_size)}
  end

  @impl true
  def handle_params(%{"id" => id} = params, _uri, socket) do
    socket = assign(socket, floor_id: id, number: revision_number(params))

    case read(socket) do
      {:ok, slices} -> {:noreply, assign_slices(socket, slices)}
      {:error, :floor_not_found} -> raise FloorNotFoundError
      {:error, :revision_not_found} -> raise RevisionNotFoundError
    end
  end

  @impl true
  def handle_event("more_revisions", _params, socket) do
    {:noreply, socket |> update(:limit, &(&1 + @page_size)) |> refresh()}
  end

  @impl true
  def handle_info(message, socket) when message in [:floors_changed, :work_orders_changed],
    do: {:noreply, refresh(socket)}

  defp revision_number(%{"revision" => value}) do
    case Integer.parse(to_string(value)) do
      {number, ""} when number > 0 -> number
      _ -> :invalid
    end
  end

  defp revision_number(_params), do: nil

  defp refresh(socket) do
    case read(socket) do
      {:ok, slices} -> assign_slices(socket, slices)
      {:error, _reason} -> socket
    end
  end

  defp read(%{assigns: %{number: :invalid}}), do: {:error, :revision_not_found}

  defp read(%{assigns: assigns}),
    do: Data.Read.read(assigns.current_scope, assigns.floor_id, assigns.number, assigns.limit)

  defp assign_slices(socket, slices),
    do: socket |> assign(slices) |> assign(page_title: slices.summary.name)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} socket={@socket} section={:floors}>
      <PageContainer.page_container>
        <Layout.page>
          <:summary><Summary.summary data={@summary} /></:summary>
          <:revision><RevisionCard.revision_card switch={@switch} contents={@contents} /></:revision>
        </Layout.page>
      </PageContainer.page_container>
    </Layouts.app>
    """
  end
end
