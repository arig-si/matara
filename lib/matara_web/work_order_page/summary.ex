defmodule MataraWeb.WorkOrderPage.Summary do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.Components.Card
  alias MataraWeb.WorkOrderPage.Format
  alias MataraWeb.WorkOrderPage.SummaryElements, as: Element

  import MataraWeb.OrderComponents, only: [floor_link: 1]
  import MataraWeb.WorkComponents, only: [state_badge: 1, usd: 1]

  attr :data, :map, required: true

  def summary(assigns) do
    ~H"""
    <Card.card
      variant="theme-panel"
      class="wop-summary"
      id="work-order-summary"
      aria-labelledby="work-order-summary-title"
    >
      <.state_badge state={@data.state} class="wop-summary-state" />
      <Element.title
        id="work-order-summary-title"
        class={@data.state == "cancelled" && "work-cancelled"}
      >
        {@data.title}
      </Element.title>
      <Element.facts>
        <Element.fact label="Took">{Format.duration(@data.elapsed_seconds)}</Element.fact>
        <Element.fact label="Waited for you">
          {Format.duration(@data.waiting_for_customer_seconds)}
        </Element.fact>
        <Element.fact label="Spent">
          {usd(@data.spent_nano)}<span class="wop-summary-budget"> of {usd(@data.budget_nano)}</span>
        </Element.fact>
      </Element.facts>
      <Element.details>
        <.floor_link floor={%{id: @data.floor_id, name: @data.floor_name}} />
        {" · submitted "}<Element.moment at={@data.started_at} />
      </Element.details>
    </Card.card>
    """
  end
end
