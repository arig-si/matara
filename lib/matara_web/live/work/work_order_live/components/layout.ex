defmodule MataraWeb.Work.WorkOrderLive.Components.Layout do
  @moduledoc false
  use Phoenix.Component

  import MataraWeb.Components.MishkaDrawer, only: [mishka_drawer: 1]
  import MataraWeb.Components.MishkaLayout, only: [mishka_grid: 1]

  alias Phoenix.LiveView.JS

  attr :close_href, :string, required: true
  attr :work_item_open?, :boolean, default: false
  attr :needs_you_shown?, :boolean, default: true
  attr :outcome_shown?, :boolean, default: true
  attr :gantt_shown?, :boolean, default: true

  slot :summary, required: true
  slot :needs_you, required: true
  slot :outcome, required: true
  slot :request, required: true
  slot :gantt, required: true
  slot :work_item, required: true

  def page(assigns) do
    ~H"""
    <.mishka_grid cols="grid-cols-[minmax(0,1fr)]" gap="gap-(--panel-gap)" class="pb-10">
      <div id="wop-cell-summary" class="min-w-0">{render_slot(@summary)}</div>
      <div :if={@needs_you_shown?} id="wop-cell-needs-you" class="min-w-0 scroll-mt-20">
        {render_slot(@needs_you)}
      </div>
      <div :if={@outcome_shown?} id="wop-cell-outcome" class="min-w-0">
        {render_slot(@outcome)}
      </div>
      <div id="wop-cell-request" class="min-w-0">{render_slot(@request)}</div>
      <div :if={@gantt_shown?} id="wop-cell-gantt" class="min-w-0">
        {render_slot(@gantt)}
      </div>
    </.mishka_grid>
    <.mishka_drawer
      :if={@work_item_open?}
      id="work-order-work-item-panel"
      position="right"
      size="extra_large"
      wrapper_class="max-w-screen"
      title="Work Item"
      show
      on_hide={JS.patch(@close_href)}
      on_hide_away={JS.patch(@close_href)}
    >
      {render_slot(@work_item)}
    </.mishka_drawer>
    """
  end
end
