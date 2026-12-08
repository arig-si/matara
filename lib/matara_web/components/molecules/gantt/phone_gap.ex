defmodule MataraWeb.Components.Molecules.Gantt.PhoneGap do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.Work.WorkOrderLive.Format

  attr :from, :integer, required: true
  attr :to, :integer, required: true
  attr :reason, :string, required: true

  def gap(assigns) do
    ~H"""
    <div class="gantt-phone-gap">
      {Format.duration(div(@to - @from, 1000))} · {@reason}
    </div>
    """
  end
end
