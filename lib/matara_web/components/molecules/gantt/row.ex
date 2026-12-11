defmodule MataraWeb.Components.Molecules.Gantt.Row do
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
    <.link patch={@href} class="gantt-row" aria-current={@selected && "true"}>
      <span class="gantt-label-cell">
        <span class="gantt-title">{@title}</span>
        <span :if={@station} class="gantt-station">{@station}</span>
        <span :if={@mark} class="gantt-mark">{@mark}</span>
      </span>
      <span class="gantt-track">
        <Bar.bar :if={@bars.shown?} kind={:span} left={@bars.span.left} width={@bars.span.width} />
        <Bar.bar :for={w <- @bars.work} kind={:work} left={w.left} width={w.width} />
        <Bar.bar :for={n <- @bars.needs} kind={:needs} left={n.left} width={n.width} />
        <Bar.bar :for={h <- @bars.blocked} kind={:blocked} left={h.left} width={h.width} />
      </span>
    </.link>
    """
  end
end
