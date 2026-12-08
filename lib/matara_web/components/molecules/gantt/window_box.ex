defmodule MataraWeb.Components.Molecules.Gantt.WindowBox do
  @moduledoc false
  use Phoenix.Component

  def window_box(assigns) do
    ~H"""
    <div class="gantt-window" data-gantt-window></div>
    """
  end
end
