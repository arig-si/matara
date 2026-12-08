defmodule MataraWeb.Components.Molecules.Gantt.Band do
  @moduledoc false
  use Phoenix.Component

  attr :left, :float, required: true
  attr :width, :float, required: true
  attr :duration, :string, required: true
  attr :reason, :string, required: true

  def band(assigns) do
    ~H"""
    <div class="gantt-band" style={"--l:#{Float.round(@left, 1)};--w:#{@width}"}>
      <span class="gantt-band-text">{@duration} · {@reason}</span>
    </div>
    """
  end
end
