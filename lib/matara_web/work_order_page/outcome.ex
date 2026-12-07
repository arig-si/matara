defmodule MataraWeb.WorkOrderPage.Outcome do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.Components.Card
  alias MataraWeb.WorkOrderPage.Expandable
  alias MataraWeb.WorkOrderPage.OutcomeElements, as: Element

  attr :data, :map, required: true

  def outcome(assigns) do
    ~H"""
    <Card.card
      variant="theme-panel"
      class="wop-outcome"
      id="work-order-outcome"
      aria-labelledby="work-order-outcome-label"
    >
      <h2 id="work-order-outcome-label" class="theme-heading">Outcome</h2>
      <.body :if={@data.status == :accepted} data={@data} />
      <.reason :if={@data.status == :cancelled} reason={@data.cancel_reason} />
      <Element.note :if={@data.status == :open}>The Work Order has not ended yet.</Element.note>
    </Card.card>
    """
  end

  attr :data, :map, required: true

  defp body(assigns) do
    ~H"""
    <Expandable.expandable_markdown
      :if={@data.result}
      id="work-order-result"
      text={@data.result}
      more="Show the full result"
      less="Show less"
    />
    <Element.note :if={is_nil(@data.result)}>No result was written.</Element.note>
    <section :if={@data.attachments != []} aria-labelledby="work-order-attachments-label">
      <h3 id="work-order-attachments-label" class="theme-label">Attachments</h3>
      <Element.link_list links={@data.attachments} />
    </section>
    """
  end

  attr :reason, :string, default: nil

  defp reason(assigns) do
    ~H"""
    <p class="theme-label">Why it was cancelled</p>
    <Element.quote :if={@reason}>{@reason}</Element.quote>
    <Element.note :if={is_nil(@reason)}>No reason was recorded.</Element.note>
    """
  end
end
