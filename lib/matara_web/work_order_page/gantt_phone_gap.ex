defmodule MataraWeb.WorkOrderPage.GanttPhoneGap do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.WorkOrderPage.Format

  attr :from, :integer, required: true
  attr :to, :integer, required: true
  attr :reason, :string, required: true

  def gap(assigns) do
    ~H"""
    <div class="gantt-phone-gap">
      {Format.duration(div(@to - @from, 1000))} · {String.downcase(@reason)}
    </div>
    """
  end
end
