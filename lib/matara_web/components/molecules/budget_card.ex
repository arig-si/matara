defmodule MataraWeb.Components.Molecules.BudgetCard do
  @moduledoc """
  A card with what a Work Order has spent of its budget, as a figure, a percent and a meter.

  `over?` marks the card when the budget is used up. The `action` slot sits at the end of the card.
  """
  use Phoenix.Component

  alias MataraWeb.Components.Card
  alias MataraWeb.Components.Headless.Meter

  import MataraWeb.WorkComponents, only: [usd: 1]

  attr :id, :string, required: true
  attr :spent_nano, :integer, required: true
  attr :budget_nano, :integer, required: true
  attr :over?, :boolean, default: false
  attr :class, :any, default: nil
  slot :action

  def budget_card(assigns) do
    ~H"""
    <Card.card
      id={@id}
      variant="theme-panel"
      class={["budget-card", @class]}
      aria-label="Budget"
      data-over={@over?}
    >
      <p class="theme-label">Budget</p>
      <p class="theme-fact">{usd(@spent_nano)}</p>
      <p class="budget-card-meta">
        of {usd(@budget_nano)}<span :if={@budget_nano > 0}> · {percent(@spent_nano, @budget_nano)}%</span>
        <strong :if={@over?} class="budget-card-flag">Over budget</strong>
      </p>
      <Meter.meter
        id={"#{@id}-meter"}
        value={@spent_nano}
        max={max(1, @budget_nano)}
        value_text={"#{usd(@spent_nano)} of #{usd(@budget_nano)}"}
        aria-label="Budget spent"
      />
      <div :if={@action != []} class="budget-card-action">{render_slot(@action)}</div>
    </Card.card>
    """
  end

  defp percent(spent_nano, budget_nano), do: round(100 * spent_nano / budget_nano)
end
