defmodule MataraWeb.WorkOrderPage.TimelineRow do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.WorkOrderPage.TimelineBar

  attr :href, :string, required: true
  attr :selected, :boolean, default: false
  attr :title, :string, required: true
  attr :station, :string, default: nil
  attr :span, :map, required: true
  attr :work, :list, required: true

  def row(assigns) do
    ~H"""
    <.link patch={@href} class="tl-row" aria-current={@selected && "true"}>
      <span class="tl-label-cell">
        <span class="tl-title">{@title}</span>
        <span :if={@station} class="tl-station">{@station}</span>
      </span>
      <span class="tl-track">
        <TimelineBar.bar kind={:span} left={@span.left} width={@span.width} />
        <TimelineBar.bar :for={w <- @work} kind={:work} left={w.left} width={w.width} />
      </span>
    </.link>
    """
  end
end
