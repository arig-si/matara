defmodule MataraWeb.Work.WorkOrderLive.Components.Layout do
  @moduledoc false
  use Phoenix.Component

  import MataraWeb.Components.MishkaIcon, only: [mishka_icon: 1]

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
    <div class="wop-layout">
      <div id="wop-cell-summary" class="wop-cell wop-cell-summary">{render_slot(@summary)}</div>
      <div :if={@needs_you_shown?} id="wop-cell-needs-you" class="wop-cell wop-cell-needs-you">
        {render_slot(@needs_you)}
      </div>
      <div :if={@outcome_shown?} id="wop-cell-outcome" class="wop-cell wop-cell-outcome">
        {render_slot(@outcome)}
      </div>
      <div id="wop-cell-request" class="wop-cell wop-cell-request">{render_slot(@request)}</div>
      <div :if={@gantt_shown?} id="wop-cell-gantt" class="wop-cell wop-cell-gantt">
        <div class="wop-gantt-row">
          <div class="wop-gantt-main">{render_slot(@gantt)}</div>
          <aside
            :if={@work_item_open?}
            id="work-order-work-item-panel"
            class="wop-work-item-panel"
            aria-label="Work Item details"
            phx-window-keydown={JS.patch(@close_href)}
            phx-key="escape"
          >
            <div class="wop-work-item-bar">
              <.link patch={@close_href} class="wop-work-item-close">
                <.mishka_icon name="hero-x-mark" class="size-5" /> Close
              </.link>
            </div>
            <div class="wop-work-item-body">{render_slot(@work_item)}</div>
          </aside>
        </div>
      </div>
    </div>
    """
  end
end
