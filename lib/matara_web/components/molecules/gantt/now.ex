defmodule MataraWeb.Components.Molecules.Gantt.Now do
  @moduledoc false
  use Phoenix.Component

  attr :x, :float, required: true

  def line(assigns) do
    ~H"""
    <div class="gantt-now" style={"--l:#{Float.round(@x, 1)}"} aria-hidden="true"></div>
    """
  end

  attr :x, :float, required: true

  def label(assigns) do
    ~H"""
    <span class="gantt-now-label" style={"--l:#{Float.round(@x, 1)}"}>now</span>
    """
  end

  attr :x, :float, required: true

  def strip_line(assigns) do
    ~H"""
    <div class="gantt-strip-now" style={"--l:#{Float.round(@x, 1)}"}></div>
    """
  end

  attr :x, :float, required: true

  def phone_line(assigns) do
    ~H"""
    <div class="gantt-phone-now" style={"--l:#{Float.round(@x, 1)}"} aria-hidden="true">
      <span class="gantt-now-label">now</span>
    </div>
    """
  end
end
