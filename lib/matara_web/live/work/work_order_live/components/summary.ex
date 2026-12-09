defmodule MataraWeb.Work.WorkOrderLive.Components.Summary do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.Components.MishkaButton
  alias MataraWeb.Components.MishkaCard
  alias MataraWeb.Components.Headless.Meter
  alias MataraWeb.Components.Molecules.Fact
  alias MataraWeb.Components.Molecules.StepLine
  alias MataraWeb.Work.WorkOrderLive.Components.SummaryElements, as: Element
  alias Phoenix.LiveView.JS

  import MataraWeb.OrderComponents, only: [floor_link: 1]
  import MataraWeb.WorkComponents, only: [usd: 1]

  attr :data, :map, required: true

  def summary(assigns) do
    ~H"""
    <MishkaCard.mishka_card
      variant="theme-panel"
      class={["wop-summary", is_nil(@data.ended_at) && "wop-summary-running"]}
      id="work-order-summary"
      aria-labelledby="work-order-summary-title"
    >
      <Element.details class="wop-summary-floor">
        <.floor_link floor={%{id: @data.floor_id, name: @data.floor_name}} />
      </Element.details>
      <Element.title id="work-order-summary-title">{@data.title}</Element.title>
      <Element.details class="wop-summary-submission">{submission(@data)}</Element.details>
      <StepLine.step_line
        id="work-order-steps"
        class="wop-summary-steps"
        label="Progress of this Work Order"
        state={@data.phase.state}
        current={@data.phase.label}
        next={@data.phase.next}
        number={@data.phase.step}
        total={@data.phase.steps}
      />
      <Fact.facts class="wop-summary-tiles">
        <Fact.fact id="work-order-state" label={state_label(@data.phase)}>
          {@data.phase.duration || @data.phase.at}
          <:below :if={@data.phase.detail}>{@data.phase.detail}</:below>
        </Fact.fact>
        <Fact.fact
          id="work-order-budget"
          label="Spent"
          flag={@data.paused_at && "Over budget"}
        >
          {usd(@data.spent_nano)}<span class="wop-summary-budget"> of {usd(@data.budget_nano)}</span>
          <:below>
            <Meter.meter
              id="work-order-budget-meter"
              value={@data.spent_nano}
              max={max(1, @data.budget_nano)}
              value_text={"#{usd(@data.spent_nano)} of #{usd(@data.budget_nano)}"}
              aria-label="Budget spent"
            />
          </:below>
        </Fact.fact>
        <Fact.fact id="work-order-work-items" label="Work Items">
          {@data.items.done} of {@data.items.total} done
          <:below :if={@data.items.now != []}>Now: {Enum.join(@data.items.now, ", ")}</:below>
        </Fact.fact>
      </Fact.facts>
      <Element.actions :if={@data.actionable? and is_nil(@data.ended_at)}>
        <MishkaButton.mishka_button
          rounded="rounded-control"
          id="work-order-cancel"
          type="button"
          variant="outline"
          color="natural"
          size="small"
          phx-click="start_cancel"
        >
          Cancel
        </MishkaButton.mishka_button>
        <MishkaButton.mishka_button
          rounded="rounded-control"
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
        </MishkaButton.mishka_button>
      </Element.actions>
    </MishkaCard.mishka_card>
    """
  end

  defp state_label(%{duration: nil, label: label}), do: label
  defp state_label(%{label: label}), do: "#{label} for"

  defp submission(data) do
    [
      data.first_sentence,
      "Revision #{data.revision}",
      "submitted by #{data.submitted_by}, #{data.submitted_at}"
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end
end
