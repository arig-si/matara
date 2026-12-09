defmodule MataraWeb.Work.WorkOrderLive.Components.Gantt do
  @moduledoc false
  use Phoenix.Component
  use MataraWeb, :verified_routes

  import MataraWeb.Components.MishkaTypography, only: [mishka_h2: 1]

  alias MataraWeb.Components.MishkaCard
  alias MataraWeb.Components.Molecules.Gantt, as: GanttMolecule

  attr :data, :any, required: true

  def gantt(assigns) do
    ~H"""
    <MishkaCard.mishka_card
      padding="extra_large"
      rounded="medium"
      class="min-w-0 space-y-2 [--gantt-bleed:var(--panel-padding)] max-sm:overflow-clip"
      aria-labelledby="work-order-gantt-label"
    >
      <.mishka_h2 id="work-order-gantt-label" size="text-lg" font_weight="font-bold">
        Gantt
      </.mishka_h2>
      <GanttMolecule.gantt
        id="work-order-gantt"
        data={@data}
        item_href={&~p"/orders/#{@data.order_id}?item=#{&1}"}
      />
    </MishkaCard.mishka_card>
    """
  end
end
