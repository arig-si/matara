defmodule MataraWeb.Components.Molecules.WorkItemsCard do
  @moduledoc """
  A card with how many Work Items are done of all of them, and what is happening to the rest now.

  `now` is a list of `{label, count}`; the card shows each count that is above zero.
  """
  use Phoenix.Component

  alias MataraWeb.Components.Card

  attr :id, :string, required: true
  attr :done, :integer, required: true
  attr :total, :integer, required: true
  attr :now, :list, default: []
  attr :class, :any, default: nil

  def work_items_card(assigns) do
    assigns = assign(assigns, :now, Enum.filter(assigns.now, fn {_label, count} -> count > 0 end))

    ~H"""
    <Card.card
      id={@id}
      variant="theme-panel"
      class={["work-items-card", @class]}
      aria-label="Work Items"
    >
      <p class="theme-label">Work Items</p>
      <p class="theme-fact">{@done} of {@total}</p>
      <p :if={@now != []} class="work-items-card-now">
        {Enum.map_join(@now, " · ", fn {label, count} -> "#{count} #{label}" end)}
      </p>
    </Card.card>
    """
  end
end
