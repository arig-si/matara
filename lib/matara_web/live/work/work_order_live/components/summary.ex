defmodule MataraWeb.Work.WorkOrderLive.Components.Summary do
  @moduledoc false
  use Phoenix.Component

  import MataraWeb.Components.MishkaLayout, only: [mishka_flex: 1]
  import MataraWeb.Components.MishkaProgress, only: [mishka_progress: 1]
  import MataraWeb.Components.MishkaTypography, only: [mishka_h1: 1, mishka_p: 1]
  import MataraWeb.OrderComponents, only: [floor_link: 1]
  import MataraWeb.WorkComponents, only: [usd: 1]

  alias MataraWeb.Components.MishkaButton
  alias MataraWeb.Components.MishkaCard
  alias MataraWeb.Components.Molecules.Fact
  alias MataraWeb.Components.Molecules.StepLine
  alias Phoenix.LiveView.JS

  attr :data, :map, required: true

  def summary(assigns) do
    ~H"""
    <MishkaCard.mishka_card
      padding="extra_large"
      rounded="medium"
      class="space-y-3 md:space-y-4 wrap-anywhere"
      id="work-order-summary"
      aria-labelledby="work-order-summary-title"
    >
      <.mishka_p size="text-[13px]" class="text-(--muted)">
        <.floor_link floor={%{id: @data.floor_id, name: @data.floor_name}} />
      </.mishka_p>
      <.mishka_flex direction="flex-col md:flex-row" gap="gap-3" justify="md:justify-between">
        <.mishka_h1
          id="work-order-summary-title"
          size="text-[26px] md:text-4xl"
          font_weight="font-extrabold"
          class="leading-tight text-balance min-w-0"
        >
          {@data.title}
        </.mishka_h1>
        <.mishka_flex
          :if={@data.actionable? and is_nil(@data.ended_at)}
          gap="gap-2"
          class="shrink-0 self-start max-md:w-full"
        >
          <MishkaButton.mishka_button
            rounded="rounded-control"
            id="work-order-cancel"
            type="button"
            variant="outline"
            color="natural"
            size="small"
            class="max-md:flex-1"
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
            class="max-md:flex-1"
            phx-click={
              if @data.paused_at,
                do: JS.focus(to: "#work-order-new-budget"),
                else: "start_change_budget"
            }
          >
            Change budget
          </MishkaButton.mishka_button>
        </.mishka_flex>
      </.mishka_flex>
      <.mishka_p size="text-[13px]" class="text-(--muted)">{submission(@data)}</.mishka_p>
      <StepLine.step_line
        id="work-order-steps"
        label="Progress of this Work Order"
        state={@data.phase.state}
        current={@data.phase.label}
        next={@data.phase.next}
        number={@data.phase.step}
        total={@data.phase.steps}
      />
      <Fact.facts orientation="responsive">
        <Fact.fact
          id="work-order-state"
          label={state_label(@data.phase)}
          value={@data.phase.duration || @data.phase.at}
          note={@data.phase.detail}
        />
        <Fact.fact
          id="work-order-budget"
          label="Spent"
          value={"#{usd(@data.spent_nano)} of #{usd(@data.budget_nano)}"}
          flag={@data.paused_at && "Over budget"}
        >
          <div id={"work-order-budget-meter-#{percent(@data.spent_nano, @data.budget_nano)}"}>
            <.mishka_progress
              value={percent(@data.spent_nano, @data.budget_nano)}
              variant="default"
              color="primary"
              aria-label="Budget spent"
              aria-valuetext={"#{usd(@data.spent_nano)} of #{usd(@data.budget_nano)}"}
            />
          </div>
        </Fact.fact>
        <Fact.fact
          id="work-order-work-items"
          label="Work Items"
          value={"#{@data.items.done} of #{@data.items.total} done"}
          note={@data.items.now != [] && "Now: #{Enum.join(@data.items.now, ", ")}"}
        />
      </Fact.facts>
    </MishkaCard.mishka_card>
    """
  end

  defp percent(spent, budget), do: min(100, div(max(spent, 0) * 100, max(1, budget)))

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
