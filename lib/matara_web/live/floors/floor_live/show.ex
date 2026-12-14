defmodule MataraWeb.Floors.FloorLive.Show do
  @moduledoc """
  The Floor page of the new UI, at a development route until it takes over the real one.
  It shows the summary, editing the Floor, and the chosen Revision's contents.
  """

  use MataraWeb, :live_view

  alias Matara.CrossContext
  alias Matara.Floors
  alias MataraWeb.Floors.FloorLive.Data
  alias MataraWeb.Floors.FloorNotFoundError
  alias MataraWeb.Floors.RevisionNotFoundError
  alias MataraWeb.Floors.StationNotFoundError

  @page_size 20

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Floors.subscribe()
      CrossContext.subscribe_orders()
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
  def handle_event("more_revisions", _params, socket),
    do: {:noreply, socket |> update(:limit, &(&1 + @page_size)) |> refresh()}

  def handle_event("close_station", _params, socket) do
    %{floor_id: id, number: number} = socket.assigns
    {:noreply, push_patch(socket, to: page_path(id, number))}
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
      {:ok, _floor} -> {:noreply, socket |> assign(edit: nil) |> refresh()}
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
        {:noreply, socket |> assign(edit: nil) |> push_navigate(to: "/dev/floors")}

      {:error, reason} ->
        {:noreply, update(socket, :edit, &Data.Edit.not_deleted(&1, reason))}
    end
  end

  @impl true
  def handle_info(message, socket) when message in [:floors_changed, :work_orders_changed],
    do: {:noreply, refresh(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.shell flash={@flash} socket={@socket} section={:floors}>
      <LiveSvelte.svelte
        name="FloorSummary"
        id="floor-summary"
        props={
          %{
            floor: props(@summary, @current_scope),
            revision: revision_props(@switch, @contents, @floor_id, @number),
            station: drawer_props(@station),
            edit: edit_props(@edit)
          }
        }
        socket={@socket}
      />
    </Layouts.shell>
    """
  end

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

  defp refresh(socket) do
    case read(socket) do
      {:ok, slices} -> assign_slices(socket, slices)
      {:error, :floor_not_found} -> close_edit_of_deleted_floor(socket)
      {:error, _reason} -> socket
    end
  end

  defp close_edit_of_deleted_floor(%{assigns: %{edit: nil}} = socket), do: socket

  defp close_edit_of_deleted_floor(socket),
    do: socket |> assign(edit: nil) |> put_flash(:error, "This Floor no longer exists.")

  defp assign_slices(socket, slices),
    do:
      assign(socket,
        summary: slices.summary,
        switch: slices.switch,
        contents: slices.contents,
        station: slices.station,
        page_title: slices.summary.name
      )

  defp revision_props(switch, contents, floor_id, number) do
    current = Enum.find(switch.items, &(&1.number == switch.selected))

    %{
      number: current.number,
      frozen: current.frozen?,
      isDefault: current.default?,
      more: switch.more?,
      choices:
        for item <- switch.items do
          %{
            id: to_string(item.number),
            number: item.number,
            frozen: item.frozen?,
            isDefault: item.default?,
            current: item.number == switch.selected,
            href: "/dev/floors/#{floor_id}?revision=#{item.number}"
          }
        end,
      shape: contents.shape && group_props(contents.shape, &page_path(floor_id, number, &1)),
      settings: settings_props(contents.settings),
      skills: contents.skills,
      secrets: contents.secrets,
      extensions: contents.extensions
    }
  end

  defp settings_props(settings) do
    %{
      handoffRounds: settings.handoff_rounds,
      runtime: for({key, value} <- settings.runtime, do: %{key: key, value: value}),
      loadOnStart: settings.load_on_start
    }
  end

  defp group_props(group, href) do
    %{
      id: group.id,
      name: group.name,
      root: group.root && station_props(group.root, href),
      sends: Enum.map(group.sends, &branch_props(&1, href)),
      loose: Enum.map(group.loose, &branch_props(&1, href))
    }
  end

  defp branch_props({:station, station}, href),
    do: %{id: station.id, station: station_props(station, href)}

  defp branch_props({:group, group}, href), do: %{id: group.id, group: group_props(group, href)}

  defp station_props(station, href),
    do: %{id: station.id, label: station.title || station.name, href: href.(station.id)}

  defp drawer_props(nil), do: nil

  defp drawer_props(station) do
    %{
      id: station.id,
      name: station.name,
      title: station.title,
      job: station.job,
      root: station.root?,
      group: station.group,
      profiles: Enum.map(station.profiles, &Map.take(&1, [:name, :harness, :model])),
      skills: station.skills
    }
  end

  defp page_path(floor_id, number, station_id \\ nil) do
    query =
      [revision: number, station: station_id]
      |> Enum.reject(fn {_, value} -> is_nil(value) end)
      |> URI.encode_query()

    path = "/dev/floors/#{floor_id}"
    if query == "", do: path, else: "#{path}?#{query}"
  end

  defp props(summary, scope) do
    %{
      name: summary.name,
      defaultRevision: summary.default_revision_number,
      revisions: summary.revisions,
      stations: summary.stations,
      open: summary.open,
      needsYou: summary.needs_you,
      floorsHref: "/dev/floors",
      editable: Bodyguard.permit?(Floors, :update_floor, scope)
    }
  end

  defp edit_props(nil), do: nil

  defp edit_props(edit) do
    %{
      floorName: edit.floor_name,
      name: edit.name,
      revisionId: to_string(edit.revision_id),
      revisions:
        for revision <- edit.revisions do
          frozen = if revision.frozen, do: " (frozen)", else: ""

          %{value: to_string(revision.id), label: "Revision #{revision.number}#{frozen}"}
        end,
      nameError: List.first(edit.name_errors),
      revisionError: List.first(edit.revision_errors),
      error: edit.error,
      confirming: edit.confirming?
    }
  end
end
