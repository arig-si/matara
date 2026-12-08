defmodule MataraWeb.Work.WorkOrderLive.Components.Summary do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.Components.Card
  alias MataraWeb.Components.Molecules.Fact
  alias MataraWeb.Components.Molecules.StepStrip
  alias MataraWeb.Work.WorkOrderLive.Format
  alias MataraWeb.Work.WorkOrderLive.Components.SummaryElements, as: Element
  alias Phoenix.LiveView.JS

  import MataraWeb.OrderComponents, only: [floor_link: 1]
  import MataraWeb.WorkComponents, only: [usd: 1]

  attr :data, :map, required: true

  def summary(assigns) do
    ~H"""
    <Card.card
      variant="theme-panel"
      class={[
        "wop-summary",
        @data.stage == :submitted && "wop-summary-submitted",
        (@data.stage != :submitted and is_nil(@data.ended_at)) && "wop-summary-running"
      ]}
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
    <.floor_line data={@data} />
    <Element.title id="work-order-summary-title">{@data.title}</Element.title>
    <.steps data={@data} />
    <.actions data={@data} />
    """
  end

  attr :data, :map, required: true

  defp started(assigns) do
    ~H"""
    <.floor_line data={@data} />
    <Element.title id="work-order-summary-title">{@data.title}</Element.title>
    <.steps data={@data} />
    <Fact.facts :if={@data.ended_at}>
      <Fact.fact label="Took">{Format.duration(@data.elapsed_seconds)}</Fact.fact>
      <Fact.fact label="Waited for you">
        {Format.duration(@data.waiting_for_customer_seconds)}
      </Fact.fact>
      <.spent data={@data} />
    </Fact.facts>
    <Fact.facts :if={is_nil(@data.ended_at)}>
      <Fact.fact :if={is_nil(@data.pushed_back_waiting_seconds)} label="In work for">
        {Format.duration(@data.in_work_seconds)}
      </Fact.fact>
      <Fact.fact :if={@data.pushed_back_waiting_seconds} label="Waiting for your amendment">
        {Format.duration(@data.pushed_back_waiting_seconds)}
      </Fact.fact>
      <Fact.fact :if={@data.review_waiting_seconds} label="Waiting for your review">
        {Format.duration(@data.review_waiting_seconds)}
      </Fact.fact>
      <Fact.fact :if={@data.paused_seconds > 0} label="Paused for">
        {Format.duration(@data.paused_seconds)}
      </Fact.fact>
      <Fact.fact :if={@data.held_count > 0} label="On hold">
        {@data.held_count} Work {if @data.held_count == 1, do: "Item", else: "Items"}
      </Fact.fact>
      <Fact.fact :if={@data.waiting_for_customer_seconds >= 60} label="Waited for you">
        {Format.duration(@data.waiting_for_customer_seconds)}
      </Fact.fact>
      <.spent data={@data} />
    </Fact.facts>
    <.actions :if={is_nil(@data.ended_at)} data={@data} />
    """
  end

  attr :data, :map, required: true

  defp actions(assigns) do
    ~H"""
    <Element.actions>
      <Element.action id="work-order-cancel" phx-click="start_cancel">Cancel</Element.action>
      <Element.action
        id="work-order-change-budget"
        phx-click={
          if @data.paused_at,
            do: JS.focus(to: "#work-order-new-budget"),
            else: "start_change_budget"
        }
      >
        Change budget
      </Element.action>
    </Element.actions>
    """
  end

  attr :data, :map, required: true

  defp spent(assigns) do
    ~H"""
    <Fact.fact label="Spent" flag={@data.paused_at && "Over budget"}>
      {usd(@data.spent_nano)}<span class="wop-summary-budget"> of {usd(@data.budget_nano)}</span>
    </Fact.fact>
    """
  end

  attr :data, :map, required: true

  defp floor_line(assigns) do
    ~H"""
    <Element.details>
      <.floor_link floor={%{id: @data.floor_id, name: @data.floor_name}} />
    </Element.details>
    """
  end

  attr :data, :map, required: true

  defp steps(assigns) do
    ~H"""
    <StepStrip.step_strip
      label="Progress of this Work Order"
      steps={@data.progress}
      class="wop-summary-steps"
    />
    """
  end
end
