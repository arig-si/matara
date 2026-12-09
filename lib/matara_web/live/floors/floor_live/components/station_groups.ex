defmodule MataraWeb.Floors.FloorLive.Components.StationGroups do
  @moduledoc false
  use Phoenix.Component

  import MataraWeb.Components.MishkaBadge, only: [mishka_badge: 1]
  import MataraWeb.Components.MishkaTypography, only: [mishka_h4: 1, mishka_h5: 1, mishka_p: 1]

  alias MataraWeb.Floors.FloorLive.Components.Section

  attr :groups, :list, required: true
  attr :station_count, :integer, required: true

  def station_groups(assigns) do
    ~H"""
    <Section.section id="floor-station-groups" title="Station Groups">
      <.mishka_p :if={@station_count == 0} id="floor-stations-none" class="text-(--muted)">
        This Revision has no Stations.
      </.mishka_p>
      <.group :for={group <- @groups} group={group} />
    </Section.section>
    """
  end

  attr :group, :map, required: true

  defp group(assigns) do
    ~H"""
    <section
      id={"floor-group-#{@group.id}"}
      aria-labelledby={"floor-group-#{@group.id}-name"}
      class="space-y-3"
    >
      <.mishka_h4 id={"floor-group-#{@group.id}-name"} size="text-base" font_weight="font-bold">
        {@group.name}
      </.mishka_h4>
      <.mishka_p :if={@group.stations == []} class="text-(--muted)">
        No Stations in this group.
      </.mishka_p>
      <.station :for={station <- @group.stations} station={station} />
      <div
        :if={@group.children != []}
        class="ml-3 space-y-4 border-l border-(--border) pl-3 md:ml-5 md:pl-5"
      >
        <.group :for={child <- @group.children} group={child} />
      </div>
    </section>
    """
  end

  attr :station, :map, required: true

  defp station(assigns) do
    ~H"""
    <article
      id={"floor-station-#{@station.id}"}
      aria-labelledby={"floor-station-#{@station.id}-name"}
      class="space-y-1.5 rounded-(--panel-radius) border border-(--border) p-3"
    >
      <.mishka_h5 id={"floor-station-#{@station.id}-name"} size="text-[15px]" font_weight="font-bold">
        {@station.title || @station.name}
        <span :if={@station.title} class="font-normal text-(--muted)">· {@station.name}</span>
        <.mishka_badge :if={@station.root?} size="extra_small" color="primary" variant="outline">
          Root of its group
        </.mishka_badge>
      </.mishka_h5>
      <.mishka_p :if={@station.job} class="text-sm">{@station.job}</.mishka_p>
      <div :if={@station.profiles != []} class="flex flex-wrap items-center gap-1.5">
        <span class="text-xs font-semibold text-(--muted)">Profiles</span>
        <.mishka_badge :for={profile <- @station.profiles} color="natural" variant="outline">
          {profile.name} · {profile.harness} · {profile.model}
        </.mishka_badge>
      </div>
      <div :if={@station.skills != []} class="flex flex-wrap items-center gap-1.5">
        <span class="text-xs font-semibold text-(--muted)">Skills</span>
        <.mishka_badge :for={skill <- @station.skills} color="primary" variant="outline">
          {skill}
        </.mishka_badge>
      </div>
    </article>
    """
  end
end
