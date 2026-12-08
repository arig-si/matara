defmodule MataraWeb.WorkOrderPage.Summary do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.Components.Card
  alias MataraWeb.WorkOrderPage.Format
  alias MataraWeb.WorkOrderPage.Progress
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
      <.submitted :if={@data.stage == :submitted} data={@data} />
      <.started :if={@data.stage != :submitted} data={@data} />
    </Card.card>
    """
  end

  attr :data, :map, required: true

  defp submitted(assigns) do
    ~H"""
    <Element.status state="in_handoff" class="wop-summary-state">Submitted</Element.status>
    <Element.title id="work-order-summary-title">{@data.title}</Element.title>
    <Progress.progress data={@data.progress} />
    <Element.facts>
      <Element.fact label="Submitted">
        <Element.ago at={@data.started_at} seconds={@data.elapsed_seconds} />
      </Element.fact>
      <Element.fact label="Budget">{usd(@data.budget_nano)}</Element.fact>
    </Element.facts>
    <Element.details>
      <.floor_link floor={%{id: @data.floor_id, name: @data.floor_name}} />
    </Element.details>
    <Element.actions>
      <Element.action id="work-order-cancel">Cancel</Element.action>
      <Element.action id="work-order-change-budget">Change budget</Element.action>
    </Element.actions>
    """
  end

  attr :data, :map, required: true

  defp started(assigns) do
    ~H"""
    <.state_badge state={@data.state} class="wop-summary-state" />
    <Element.title id="work-order-summary-title">{@data.title}</Element.title>
    <Progress.progress data={@data.progress} />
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
    """
  end
end
