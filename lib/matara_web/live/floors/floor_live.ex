defmodule MataraWeb.Floors.FloorLive do
  @moduledoc false
  use MataraWeb, :live_view

  alias Matara.CrossContext
  alias Matara.Floors
  alias Matara.Work
  alias MataraWeb.Components.Layouts.PageContainer
  alias MataraWeb.Floors.FloorLive.Components.EditModal
  alias MataraWeb.Floors.FloorLive.Components.Layout
  alias MataraWeb.Floors.FloorLive.Components.RevisionCard
  alias MataraWeb.Floors.FloorLive.Components.StationDetailsDrawer
  alias MataraWeb.Floors.FloorLive.Components.Summary
  alias MataraWeb.Floors.FloorLive.Data
  alias MataraWeb.Floors.FloorNotFoundError
  alias MataraWeb.Floors.RevisionNotFoundError
  alias MataraWeb.Floors.StationNotFoundError

  @page_size 20

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Floors.subscribe()
      Work.subscribe_work_orders()
    end

    {:ok,
     assign(socket, floor_id: nil, number: nil, station_id: nil, limit: @page_size, edit: nil)}
  end

  @impl true
  def handle_params(%{"id" => id} = params, _uri, socket) do
    socket =
      assign(socket, floor_id: id, number: revision_number(params), station_id: params["station"])

    case read(socket) do
      {:ok, %{station: nil}} when is_map_key(params, "station") -> raise StationNotFoundError
      {:ok, slices} -> {:noreply, assign_slices(socket, slices)}
      {:error, :floor_not_found} -> raise FloorNotFoundError
      {:error, :revision_not_found} -> raise RevisionNotFoundError
    end
  end

  @impl true
  def handle_event("more_revisions", _params, socket) do
    {:noreply, socket |> update(:limit, &(&1 + @page_size)) |> refresh()}
  end

  def handle_event("open_edit", _params, socket) do
    case Data.Edit.open(socket.assigns.current_scope, socket.assigns.floor_id) do
      {:ok, edit} -> {:noreply, assign(socket, edit: edit)}
      {:error, _reason} -> {:noreply, socket}
    end
  end

  def handle_event("close_edit", _params, socket), do: {:noreply, assign(socket, edit: nil)}

  def handle_event(_event, _params, %{assigns: %{edit: nil}} = socket), do: {:noreply, socket}

  def handle_event("change_floor", %{"floor" => params}, socket),
    do: {:noreply, update(socket, :edit, &Data.Edit.draft(&1, params))}

  def handle_event("save_floor", %{"floor" => params}, socket) do
    %{current_scope: scope, floor_id: id} = socket.assigns
    edit = Data.Edit.draft(socket.assigns.edit, params)

    attrs = Data.Edit.attrs(edit)

    case with_floor(scope, id, &CrossContext.update_floor(scope, &1, attrs)) do
      {:ok, _floor} -> {:noreply, assign(socket, edit: nil)}
      {:error, reason} -> {:noreply, assign(socket, edit: Data.Edit.not_saved(edit, reason))}
    end
  end

  def handle_event("ask_delete", _params, socket),
    do: {:noreply, update(socket, :edit, &%{&1 | confirming?: true, error: nil})}

  def handle_event("keep_floor", _params, socket),
    do: {:noreply, update(socket, :edit, &%{&1 | confirming?: false})}

  def handle_event("delete_floor", _params, socket) do
    %{current_scope: scope, floor_id: id} = socket.assigns

    case with_floor(scope, id, &CrossContext.delete_floor(scope, &1)) do
      {:ok, _floor} ->
        {:noreply, push_navigate(socket, to: ~p"/floors")}

      {:error, reason} ->
        {:noreply, update(socket, :edit, &Data.Edit.not_deleted(&1, reason))}
    end
  end

  @impl true
  def handle_info(message, socket) when message in [:floors_changed, :work_orders_changed],
    do: {:noreply, refresh(socket)}

  # Another session can delete the Floor while this one has it open.
  defp with_floor(scope, id, write) do
    write.(Floors.get_floor!(scope, id))
  rescue
    Ecto.NoResultsError -> {:error, :not_found}
  end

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
    do:
      Data.Read.read(
        assigns.current_scope,
        assigns.floor_id,
        assigns.number,
        assigns.limit,
        assigns.station_id
      )

  defp floor_path(floor_id, number, station_id \\ nil) do
    query =
      Enum.reject([revision: number, station: station_id], fn {_key, value} -> is_nil(value) end)

    ~p"/floors/#{floor_id}?#{query}"
  end

  defp assign_slices(socket, slices),
    do: socket |> assign(slices) |> assign(page_title: slices.summary.name)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} socket={@socket} section={:floors}>
      <PageContainer.page_container>
        <Layout.page>
          <:summary>
            <Summary.summary
              data={@summary}
              editable?={Bodyguard.permit?(Floors, :update_floor, @current_scope)}
            />
          </:summary>
          <:revision>
            <RevisionCard.revision_card
              switch={@switch}
              contents={@contents}
              station_href={&floor_path(@floor_id, @number, &1)}
              open_station_id={@station && @station.id}
            />
          </:revision>
        </Layout.page>
        <EditModal.edit_modal :if={@edit} data={@edit} />
        <StationDetailsDrawer.station_details_drawer
          :if={@station}
          station={@station}
          close_href={floor_path(@floor_id, @number)}
        />
      </PageContainer.page_container>
    </Layouts.app>
    """
  end
end
