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
      style={"--l:#{Float.round(@left, 1)};--w:#{Float.round(@width, 1)}"}
    ></span>
    """
  end
end
