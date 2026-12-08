defmodule MataraWeb.WorkOrderPage.Request do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.Components.Card
  alias MataraWeb.WorkOrderPage.Expandable

  attr :data, :map, required: true
  attr :last?, :boolean, default: false

  def request(assigns) do
    ~H"""
    <Card.card
      variant="theme-panel"
      class="wop-request"
      id="work-order-request"
      aria-labelledby="work-order-request-label"
    >
      <h2 id="work-order-request-label" class="theme-heading">Request</h2>
      <Expandable.expandable_markdown
        :if={@data.text}
        id="work-order-request-text"
        text={@data.text}
        more="Show the full request"
        less="Show less"
        cut={if @last?, do: "generous", else: "short"}
      />
    </Card.card>
    """
  end
end
