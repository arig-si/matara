defmodule MataraWeb.Work.WorkOrderLive.Components.Gantt do
  @moduledoc false
  use Phoenix.Component
  use MataraWeb, :verified_routes

  alias MataraWeb.Components.MishkaCard
  alias MataraWeb.Components.Molecules.Gantt, as: GanttMolecule

  attr :data, :any, required: true

  def gantt(assigns) do
    ~H"""
    <MishkaCard.mishka_card
      variant="theme-panel"
      class="wop-gantt"
      aria-labelledby="work-order-gantt-label"
    >
      <h2 id="work-order-gantt-label" class="theme-heading">Gantt</h2>
      <GanttMolecule.gantt
        id="work-order-gantt"
        data={@data}
        item_href={&~p"/orders/#{@data.order_id}?item=#{&1}"}
      />
    </MishkaCard.mishka_card>
    """
  end
end
