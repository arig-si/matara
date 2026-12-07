defmodule MataraWeb.WorkOrderPage.Layout do
  @moduledoc false
  use Phoenix.Component

  import MataraWeb.Components.Icon, only: [icon: 1]

  alias Phoenix.LiveView.JS

  attr :close_href, :string, required: true
  attr :work_item_open?, :boolean, default: false
  attr :needs_you_shown?, :boolean, default: true

  slot :summary, required: true
  slot :needs_you, required: true
  slot :outcome, required: true
  slot :timeline, required: true
  slot :work_item, required: true

  def page(assigns) do
    ~H"""
    <div class="wop-layout">
      <div class="wop-cell wop-cell-summary">{render_slot(@summary)}</div>
      <div :if={@needs_you_shown?} class="wop-cell wop-cell-needs-you">
        {render_slot(@needs_you)}
      </div>
      <div class="wop-cell wop-cell-outcome">{render_slot(@outcome)}</div>
      <div class="wop-cell wop-cell-timeline">
        <div class="wop-timeline-row">
          <div class="wop-timeline-main">{render_slot(@timeline)}</div>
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
                <.icon name="hero-x-mark" class="size-5" /> Close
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
