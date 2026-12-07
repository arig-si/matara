defmodule MataraWeb.WorkOrderPage.TimelineWindowBox do
  @moduledoc false
  use Phoenix.Component

  def window_box(assigns) do
    ~H"""
    <div class="tl-window" data-tl-window></div>
    """
  end
end
