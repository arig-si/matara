defmodule MataraWeb.WorkOrderPage.TimelinePhoneRow do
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
    <.link
      patch={@href}
      class="tl-phone-row"
      aria-current={@selected && "true"}
      data-from={Float.round(@span.left, 1)}
      data-to={Float.round(@span.left + @span.width, 1)}
    >
      <span class="tl-phone-head-line">
        <span class="tl-phone-title">{@title}</span>
        <span :if={@station} class="tl-station">{@station}</span>
      </span>
      <span class="tl-track">
        <TimelineBar.bar kind={:span} left={@span.left} width={@span.width} />
        <TimelineBar.bar :for={w <- @work} kind={:work} left={w.left} width={w.width} />
        <i class="tl-arrow tl-arrow-left"></i>
        <i class="tl-arrow tl-arrow-right"></i>
      </span>
    </.link>
    """
  end
end
