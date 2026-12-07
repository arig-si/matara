defmodule MataraWeb.WorkOrderPage.Layout do
  @moduledoc false
  use Phoenix.Component

  slot :summary, required: true
  slot :needs_you, required: true
  slot :outcome, required: true
  slot :timeline, required: true
  slot :work_item, required: true

  def page(assigns) do
    ~H"""
    <div class="wop-layout">
      <div class="wop-cell wop-cell-summary">{render_slot(@summary)}</div>
      <div class="wop-cell wop-cell-needs-you">{render_slot(@needs_you)}</div>
      <div class="wop-cell wop-cell-outcome">{render_slot(@outcome)}</div>
      <div class="wop-cell wop-cell-timeline">{render_slot(@timeline)}</div>
      <div class="wop-cell wop-cell-work-item">{render_slot(@work_item)}</div>
    </div>
    """
  end
end
