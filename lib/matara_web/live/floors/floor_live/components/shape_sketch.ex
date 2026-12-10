defmodule MataraWeb.Floors.FloorLive.Components.ShapeSketch do
  @moduledoc false
  use Phoenix.Component

  import MataraWeb.Components.MishkaIcon, only: [mishka_icon: 1]
  import MataraWeb.Components.MishkaTypography, only: [mishka_p: 1]

  alias MataraWeb.Floors.FloorLive.Components.Section
  alias MataraWeb.Floors.FloorLive.Components.StationDetailsDrawer

  @branch [
    "relative pt-2 pl-3 md:pl-6 md:first:pt-0",
    "before:absolute before:top-0 before:bottom-0 before:left-1 before:border-l before:border-(--map-line)",
    "last:before:bottom-auto last:before:h-[25px]",
    "md:before:left-3 md:first:before:top-[17px] md:last:before:h-[25px] md:only:before:hidden",
    "after:absolute after:top-[25px] after:left-1 after:w-2 after:border-t after:border-(--map-line)",
    "md:after:left-3 md:after:w-3 md:first:after:top-[17px] md:first:after:left-0 md:first:after:w-6",
    "md:first:[&>span]:top-[14.5px]"
  ]

  attr :shape, :map, default: nil
  attr :station_href, :any, required: true
  attr :open_station_id, :string, default: nil

  def shape_sketch(assigns) do
    ~H"""
    <Section.section id="floor-shape" title="Shape">
      <.mishka_p :if={!@shape} id="floor-stations-none" class="text-(--muted)">
        This Revision has no Stations.
      </.mishka_p>
      <.contents :if={@shape} node={@shape} link={%{href: @station_href, open_id: @open_station_id}} />
    </Section.section>
    """
  end

  attr :node, :map, required: true
  attr :link, :map, required: true

  defp contents(assigns) do
    assigns = assign(assigns, :branch, @branch)

    ~H"""
    <div class={["md:grid md:items-start", columns(@node)]}>
      <.tile :if={@node.root} station={@node.root} link={@link} />
      <div :if={@node.sends != [] or @node.loose != []} class="min-w-0">
        <ul :if={@node.sends != []} aria-label={"#{label(@node.root)} sends to"}>
          <li :for={destination <- @node.sends} class={@branch}>
            <span
              aria-hidden="true"
              class="absolute top-[22.5px] left-[4.5px] size-1.5 rotate-45 border-t border-r border-(--map-line) md:left-[16.5px]"
            />
            <.destination destination={destination} link={@link} />
          </li>
        </ul>
        <ul :if={@node.loose != []} class={["space-y-2", @node.root && "pt-2 pl-3 md:pl-6"]}>
          <li :for={destination <- @node.loose}>
            <.destination destination={destination} link={@link} />
          </li>
        </ul>
      </div>
    </div>
    """
  end

  attr :destination, :any, required: true
  attr :link, :map, required: true

  defp destination(%{destination: {:station, station}} = assigns) do
    assigns = assign(assigns, :station, station)

    ~H"""
    <div class="md:grid md:grid-cols-[minmax(0,15rem)]">
      <.tile station={@station} link={@link} />
    </div>
    """
  end

  defp destination(%{destination: {:group, node}} = assigns) do
    assigns = assign(assigns, :node, node)

    ~H"""
    <div
      id={"floor-shape-group-#{@node.id}"}
      role="group"
      aria-labelledby={"floor-shape-group-#{@node.id}-name"}
      class="space-y-2 rounded-(--panel-radius) border border-(--well-border) bg-(--well-fill) px-2 pt-1.5 pb-2 md:w-fit md:min-w-[min(12rem,100%)]"
    >
      <.mishka_p id={"floor-shape-group-#{@node.id}-name"} size="text-sm leading-5">
        {@node.name}
      </.mishka_p>
      <.contents node={@node} link={@link} />
    </div>
    """
  end

  attr :station, :map, required: true
  attr :link, :map, required: true

  defp tile(assigns) do
    ~H"""
    <.link
      id={"floor-shape-station-#{@station.id}"}
      patch={@link.href.(@station.id)}
      replace={@link.open_id != nil}
      phx-click={StationDetailsDrawer.keep_open()}
      aria-current={@link.open_id == @station.id && "true"}
      data-station-tile
      class={[
        "flex cursor-pointer items-center justify-between gap-2 px-3 py-1.5",
        "rounded-(--station-radius) border border-(--station-border) bg-(--station-fill)",
        "hover:border-(--accent) focus-visible:border-(--accent)",
        "aria-[current=true]:border-(--accent) aria-[current=true]:ring-1 aria-[current=true]:ring-(--accent)"
      ]}
    >
      <.mishka_p size="text-sm leading-5" font_weight="font-semibold" class="min-w-0">
        {label(@station)}
      </.mishka_p>
      <.mishka_icon name="hero-information-circle" class="size-4 shrink-0 text-(--faint)" />
    </.link>
    """
  end

  defp columns(%{root: nil}), do: nil
  defp columns(%{sends: [], loose: []}), do: "md:grid-cols-[minmax(0,15rem)]"
  defp columns(_node), do: "md:grid-cols-[minmax(0,10rem)_auto]"

  defp label(station), do: station.title || station.name
end
