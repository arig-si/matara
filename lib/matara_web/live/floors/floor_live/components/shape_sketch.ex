defmodule MataraWeb.Floors.FloorLive.Components.ShapeSketch do
  @moduledoc false
  use Phoenix.Component

  import MataraWeb.Components.MishkaTypography, only: [mishka_p: 1]

  alias MataraWeb.Floors.FloorLive.Components.Section

  # Narrow: a trunk down the left with a branch to each destination.
  # Wide: the first branch leaves the root's side and the trunk drops between the columns.
  @branch [
    "relative pt-2 pl-3 md:pl-6 md:first:pt-0",
    "before:absolute before:top-0 before:bottom-0 before:left-1 before:border-l before:border-(--map-line)",
    "last:before:bottom-auto last:before:h-[25px]",
    "md:before:left-3 md:first:before:top-[17px] md:last:before:h-[25px] md:only:before:hidden",
    "after:absolute after:top-[25px] after:left-1 after:w-2 after:border-t after:border-(--map-line)",
    "md:after:left-3 md:after:w-3 md:first:after:top-[17px] md:first:after:left-0 md:first:after:w-6",
    "md:first:[&>span]:top-[14.5px]"
  ]

  attr :shape, :map, required: true

  def shape_sketch(assigns) do
    ~H"""
    <Section.section :if={@shape} id="floor-shape" title="Shape">
      <.contents node={@shape} />
    </Section.section>
    """
  end

  attr :node, :map, required: true

  defp contents(assigns) do
    assigns = assign(assigns, :branch, @branch)

    ~H"""
    <div class="md:flex md:items-start">
      <.tile
        :if={@node.root}
        station={@node.root}
        class={
          if @node.sends == [] and @node.loose == [],
            do: "md:max-w-60",
            else: "md:w-[min(10rem,35%)] md:shrink-0"
        }
      />
      <div :if={@node.sends != [] or @node.loose != []} class="min-w-0 md:flex-1">
        <ul :if={@node.sends != []} aria-label={"#{label(@node.root)} sends to"}>
          <li :for={destination <- @node.sends} class={@branch}>
            <span
              aria-hidden="true"
              class="absolute top-[22.5px] left-[4.5px] size-1.5 rotate-45 border-t border-r border-(--map-line) md:left-[16.5px]"
            />
            <.destination destination={destination} />
          </li>
        </ul>
        <ul :if={@node.loose != []} class={["space-y-2", @node.root && "pt-2 pl-3 md:pl-6"]}>
          <li :for={destination <- @node.loose}>
            <.destination destination={destination} />
          </li>
        </ul>
      </div>
    </div>
    """
  end

  attr :destination, :any, required: true

  defp destination(%{destination: {:station, station}} = assigns) do
    assigns = assign(assigns, :station, station)

    ~H"""
    <.tile station={@station} class="md:max-w-60" />
    """
  end

  defp destination(%{destination: {:group, node}} = assigns) do
    assigns = assign(assigns, :node, node)

    ~H"""
    <div
      id={"floor-shape-group-#{@node.id}"}
      role="group"
      aria-labelledby={"floor-shape-group-#{@node.id}-name"}
      class="space-y-2 rounded-(--panel-radius) border border-(--well-border) bg-(--well-fill) px-2 pt-1.5 pb-2"
    >
      <.mishka_p id={"floor-shape-group-#{@node.id}-name"} size="text-sm leading-5">
        {@node.name}
      </.mishka_p>
      <.contents node={@node} />
    </div>
    """
  end

  attr :station, :map, required: true
  attr :class, :string, required: true

  defp tile(assigns) do
    ~H"""
    <div
      id={"floor-shape-station-#{@station.id}"}
      class={[
        "rounded-(--station-radius) border border-(--station-border) bg-(--station-fill) px-3 py-1.5",
        @class
      ]}
    >
      <.mishka_p size="text-sm leading-5" font_weight="font-semibold">{label(@station)}</.mishka_p>
    </div>
    """
  end

  defp label(station), do: station.title || station.name
end
