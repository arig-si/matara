defmodule MataraWeb.FloorsLive do
  use MataraWeb, :live_view

  alias MataraWeb.Components.Layouts.PageContainer

  alias Matara.{CrossContext, Extensions, Floors, Revisions}

  alias MataraWeb.Components.{
    MishkaAccordion,
    MishkaBadge,
    MishkaCard,
    MishkaList,
    MishkaTypography
  }

  alias MataraWeb.PageRange
  import MataraWeb.WorkComponents, only: [load_more: 1]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Floors.subscribe()
      Extensions.subscribe()
    end

    {:ok, socket |> assign(page_title: "Floors", ranges: %{}) |> load()}
  end

  @impl true
  def handle_info(message, socket) when message in [:floors_changed, :extensions_changed],
    do: {:noreply, load(socket)}

  @impl true
  def handle_event("more", %{"collection" => "floors"}, socket) do
    {:noreply, load(socket, :floors)}
  end

  def handle_event("more", %{"collection" => collection, "id" => id}, socket) do
    case Matara.Input.parse_uuid(id) do
      {:ok, id}
      when collection in [
             "revisions",
             "groups",
             "stations",
             "secret-references",
             "extension-references"
           ] ->
        {:noreply, load(socket, {collection, id})}

      _ ->
        {:noreply, socket}
    end
  end

  defp load(socket, more \\ nil) do
    %{current_scope: scope, ranges: previous} = socket.assigns

    read = fn key, fetch -> PageRange.load(previous[key], key == more, fetch) end

    with {:ok, floors} <- read.(:floors, &CrossContext.list_floors(scope, &1)),
         {:ok, branches} <- PageRange.map(floors.data, &floor_branch(scope, &1, read)) do
      ranges =
        for branch <- branches, reduce: %{floors: floors} do
          acc ->
            acc = Map.put(acc, {"revisions", branch.id}, branch.revisions)

            Enum.reduce(branch.branches, acc, fn revision, acc ->
              acc
              |> Map.put({"groups", revision.id}, revision.groups)
              |> Map.put({"stations", revision.id}, revision.stations)
              |> Map.put({"secret-references", revision.id}, revision.secret_references)
              |> Map.put({"extension-references", revision.id}, revision.extension_references)
            end)
        end

      socket
      |> assign(floors: floors, branches: branches, ranges: ranges)
      |> clear_read_error()
    else
      {:error, _} ->
        socket
        |> assign(floors: nil, branches: [], ranges: %{})
        |> put_flash(:error, "Floors unavailable")
    end
  end

  defp floor_branch(scope, floor, read) do
    with {:ok, revisions} <-
           read.({"revisions", floor.id}, &Revisions.list_revisions(scope, floor.id, &1)),
         {:ok, branches} <- PageRange.map(revisions.data, &revision_branch(scope, &1, read)) do
      {:ok, Map.merge(floor, %{revisions: revisions, branches: branches})}
    end
  end

  defp revision_branch(scope, revision, read) do
    with {:ok, groups} <-
           read.({"groups", revision.id}, &Revisions.list_groups(scope, revision.id, &1)),
         {:ok, stations} <-
           read.({"stations", revision.id}, &Revisions.list_stations(scope, revision.id, &1)),
         {:ok, secret_references} <-
           read.(
             {"secret-references", revision.id},
             &Revisions.list_secret_references(scope, revision.id, &1)
           ),
         {:ok, extension_references} <-
           read.(
             {"extension-references", revision.id},
             &Revisions.list_extension_references(scope, revision.id, &1)
           ) do
      group_ids = MapSet.new(groups.data, & &1.id)
      sorted_stations = sort_by_position(stations.data)

      {roots, children} =
        groups.data
        |> sort_by_position()
        |> Enum.split_with(&(&1.parent_group_id not in group_ids))

      {:ok,
       Map.merge(revision, %{
         groups: groups,
         stations: stations,
         secret_references: secret_references,
         extension_references: extension_references,
         root_groups: roots,
         groups_by_parent: Enum.group_by(children, & &1.parent_group_id),
         stations_by_group: Enum.group_by(sorted_stations, & &1.group_id),
         unmatched_stations: Enum.reject(sorted_stations, &(&1.group_id in group_ids))
       })}
    end
  end

  defp sort_by_position(rows), do: Enum.sort_by(rows, &{&1.position, &1.name, &1.id})

  attr :groups, :list, required: true
  attr :revision, :map, required: true

  defp group_tree(assigns) do
    ~H"""
    <MishkaList.mishka_ul :if={@groups != []} variant="base" border="none" class="space-y-3">
      <MishkaList.mishka_li
        :for={group <- @groups}
        id={"group-#{group.id}"}
        class="floor-group"
        content_class="min-w-0 space-y-2"
      >
        <p class="font-semibold wrap-anywhere">{group.name}</p>
        <% stations = Map.get(@revision.stations_by_group, group.id, []) %>
        <p :if={is_nil(group.root_station_id)} class="text-sm text-(--muted)">
          Root Station unset
        </p>
        <p
          :if={group.root_station_id && !Enum.any?(stations, &(&1.id == group.root_station_id))}
          class="text-sm text-(--muted)"
        >
          Root Station ##{group.root_station_id} · load more Stations to see it
        </p>
        <.station_list stations={stations} root_id={group.root_station_id} />
        <.group_tree
          groups={Map.get(@revision.groups_by_parent, group.id, [])}
          revision={@revision}
        />
      </MishkaList.mishka_li>
    </MishkaList.mishka_ul>
    """
  end

  attr :stations, :list, required: true
  attr :root_id, :string, default: nil

  defp station_list(assigns) do
    ~H"""
    <MishkaList.mishka_ul :if={@stations != []} variant="base" border="none" class="space-y-2">
      <MishkaList.mishka_li
        :for={station <- @stations}
        id={"station-#{station.id}"}
        icon="hero-cube"
        icon_class="size-4 shrink-0 text-(--link)"
        class="floor-station"
        content_class="min-w-0 space-y-1 wrap-anywhere"
      >
        <div class="flex flex-wrap items-baseline gap-x-2 gap-y-1">
          <span class="font-medium">{station.title || station.name}</span>
          <span :if={station.title} class="font-mono text-xs">{station.name}</span>
          <MishkaBadge.mishka_badge
            :if={station.id == @root_id}
            variant="bordered"
            color="primary"
            rounded="rounded-(--button-radius)"
          >
            Root Station
          </MishkaBadge.mishka_badge>
        </div>
        <p :if={station.job} class="text-sm whitespace-pre-wrap">{station.job}</p>
        <div :if={station.profiles != []} class="text-sm">
          <MishkaTypography.mishka_p
            size="text-[12.5px]"
            font_weight="font-semibold"
            class="text-(--muted)"
          >
            Profiles
          </MishkaTypography.mishka_p>
          <ul class="space-y-1">
            <li :for={profile <- station.profiles}>
              <span class="font-mono">{profile.name}</span>
              <span :if={profile.recommended} class="font-medium"> · Recommended</span>
              <span> · {profile.harness} / {profile.model}</span>
              <span :if={profile.effort}> · {profile.effort}</span>
              <span :if={profile.cost_hint}> · {profile.cost_hint}</span>
              <p class="whitespace-pre-wrap text-(--muted)">{profile.when}</p>
            </li>
          </ul>
        </div>
        <p :if={station.skills != []} class="text-sm">
          <MishkaTypography.mishka_small
            size="text-[12.5px]"
            font_weight="font-semibold"
            class="text-(--muted)"
          >
            Skills
          </MishkaTypography.mishka_small>
          · {Enum.join(station.skills, ", ")}
        </p>
      </MishkaList.mishka_li>
    </MishkaList.mishka_ul>
    """
  end

  defp clear_read_error(socket) do
    if Phoenix.Flash.get(socket.assigns.flash, :error) == "Floors unavailable",
      do: clear_flash(socket, :error),
      else: socket
  end
end
