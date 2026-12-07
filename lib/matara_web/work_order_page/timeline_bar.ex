defmodule MataraWeb.WorkOrderPage.TimelineBar do
  @moduledoc false
  use Phoenix.Component

  attr :kind, :atom, values: [:span, :work], required: true
  attr :left, :float, required: true
  attr :width, :float, required: true

  def bar(assigns) do
    ~H"""
    <span
      class={["tl-bar", @kind == :work && "tl-bar-work"]}
      style={"left:#{Float.round(@left, 1)}px;width:#{Float.round(max(@width, 2.0), 1)}px"}
    ></span>
    """
  end
end
