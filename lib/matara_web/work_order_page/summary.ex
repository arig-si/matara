defmodule MataraWeb.WorkOrderPage.Summary do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.Components.Card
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
        <Element.fact label="Took">{duration(@data.elapsed_seconds)}</Element.fact>
        <Element.fact label="Waited for you">
          {duration(@data.waiting_for_customer_seconds)}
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

  defp duration(seconds) when seconds < 60, do: "under a minute"

  defp duration(seconds) do
    minutes = div(seconds, 60)

    case {div(minutes, 1440), div(rem(minutes, 1440), 60), rem(minutes, 60)} do
      {0, 0, m} -> "#{m} min"
      {0, h, 0} -> "#{h} h"
      {0, h, m} -> "#{h} h #{m} min"
      {d, 0, _} -> "#{d} d"
      {d, h, _} -> "#{d} d #{h} h"
    end
  end
end
