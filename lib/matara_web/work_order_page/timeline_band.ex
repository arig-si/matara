defmodule MataraWeb.WorkOrderPage.TimelineBand do
  @moduledoc false
  use Phoenix.Component

  attr :left, :float, required: true
  attr :width, :float, required: true
  attr :duration, :string, required: true
  attr :reason, :string, required: true

  def band(assigns) do
    ~H"""
    <div
      class="tl-band"
      style={"left:calc(var(--tl-label) + #{Float.round(@left, 1)}px);width:#{@width}px"}
    >
      <span class="tl-band-text">{@duration} · {@reason}</span>
    </div>
    """
  end
end
