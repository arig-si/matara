defmodule MataraWeb.Components.Molecules.Gantt.PhoneRow do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.Components.Molecules.Gantt.Bar

  attr :href, :string, required: true
  attr :selected, :boolean, default: false
  attr :title, :string, required: true
  attr :station, :string, default: nil
  attr :bars, :map, required: true
  attr :mark, :string, default: nil

  def row(assigns) do
    ~H"""
    <.link
      patch={@href}
      class="gantt-phone-row"
      aria-current={@selected && "true"}
      data-from={Float.round(@bars.span.left, 1)}
      data-to={Float.round(@bars.span.left + @bars.span.width, 1)}
      data-no-bar={not @bars.shown?}
    >
      <span class="gantt-phone-head-line">
        <span class="gantt-phone-title">{@title}</span>
        <span :if={@station} class="gantt-station">{@station}</span>
        <span :if={@mark} class="gantt-mark">{@mark}</span>
      </span>
      <span class="gantt-track">
        <Bar.bar :if={@bars.shown?} kind={:span} left={@bars.span.left} width={@bars.span.width} />
        <Bar.bar :for={w <- @bars.work} kind={:work} left={w.left} width={w.width} />
        <Bar.bar :for={n <- @bars.needs} kind={:needs} left={n.left} width={n.width} />
        <Bar.bar :for={h <- @bars.blocked} kind={:blocked} left={h.left} width={h.width} />
        <i class="gantt-arrow gantt-arrow-left"></i>
        <i class="gantt-arrow gantt-arrow-right"></i>
      </span>
    </.link>
    """
  end
end
