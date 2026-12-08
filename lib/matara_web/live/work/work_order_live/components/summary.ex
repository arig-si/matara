defmodule MataraWeb.Work.WorkOrderLive.Components.Summary do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.Components.Button
  alias MataraWeb.Components.Card
  alias MataraWeb.Components.Molecules.{BudgetCard, StateLine, WorkItemsCard}
  alias MataraWeb.Work.WorkOrderLive.Components.SummaryElements, as: Element
  alias Phoenix.LiveView.JS

  import MataraWeb.OrderComponents, only: [floor_link: 1]

  attr :data, :map, required: true

  def summary(assigns) do
    ~H"""
    <Card.card
      variant="transparent"
      class={["wop-summary", is_nil(@data.ended_at) && "wop-summary-running"]}
      id="work-order-summary"
      aria-labelledby="work-order-summary-title"
    >
      <Element.details class="wop-summary-floor">
        <.floor_link floor={%{id: @data.floor_id, name: @data.floor_name}} />
      </Element.details>
      <Element.title id="work-order-summary-title">{@data.title}</Element.title>
      <Element.details class="wop-summary-submission">
        {@data.first_sentence} Revision {@data.revision} · submitted by {@data.submitted_by}, {@data.submitted_at}
      </Element.details>
      <StateLine.state_line
        id="work-order-state-line"
        class="wop-summary-state"
        state={@data.state_line.state}
        label={@data.state_line.label}
        note={@data.state_line.note}
        duration={@data.state_line.duration}
        at={@data.state_line.at}
        next={@data.state_line.next}
      />
      <BudgetCard.budget_card
        id="work-order-budget"
        class="wop-summary-budget-card"
        spent_nano={@data.spent_nano}
        budget_nano={@data.budget_nano}
        over?={not is_nil(@data.paused_at)}
      >
        <:action :if={@data.actionable? and is_nil(@data.ended_at)}>
          <Button.button
            id="work-order-change-budget"
            type="button"
            variant="outline"
            color="natural"
            size="small"
            phx-click={
              if @data.paused_at,
                do: JS.focus(to: "#work-order-new-budget"),
                else: "start_change_budget"
            }
          >
            Change budget
          </Button.button>
        </:action>
      </BudgetCard.budget_card>
      <WorkItemsCard.work_items_card
        id="work-order-work-items"
        class="wop-summary-items-card"
        done={@data.items.done}
        total={@data.items.total}
        now={@data.items.now}
      />
      <Element.actions :if={@data.actionable? and is_nil(@data.ended_at)}>
        <Button.button
          id="work-order-cancel"
          type="button"
          variant="transparent"
          color="natural"
          size="small"
          phx-click="start_cancel"
        >
          Cancel this Work Order
        </Button.button>
      </Element.actions>
    </Card.card>
    """
  end
end
