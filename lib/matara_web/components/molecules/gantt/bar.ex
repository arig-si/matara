defmodule MataraWeb.Components.Molecules.Gantt.Bar do
  @moduledoc false
  use Phoenix.Component

  attr :kind, :atom, values: [:span, :work, :needs, :blocked], required: true
  attr :left, :float, required: true
  attr :width, :float, required: true

  def bar(assigns) do
    ~H"""
    <span
      class={[
        "gantt-bar",
        @kind == :work && "gantt-bar-work",
        @kind == :needs && "gantt-bar-needs",
        @kind == :blocked && "gantt-bar-blocked"
      ]}
      style={"--l:#{Float.round(@left, 1)};--w:#{Float.round(@width, 1)}"}
    ></span>
    """
  end
end
