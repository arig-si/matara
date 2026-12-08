defmodule MataraWeb.Work.WorkOrderLive.Components.Placeholder do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.Components.Card

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :class, :string, default: nil
  attr :data, :any, required: true

  def box(assigns) do
    ~H"""
    <Card.card variant="theme-panel" class={["wop-box", @class]} aria-labelledby={"#{@id}-label"}>
      <h2 id={"#{@id}-label"} class="theme-heading">{@label}</h2>
      <pre id={@id} class="wop-data">{inspect(@data, pretty: true, limit: :infinity, printable_limit: :infinity, width: 80)}</pre>
    </Card.card>
    """
  end
end
