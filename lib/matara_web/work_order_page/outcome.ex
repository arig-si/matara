defmodule MataraWeb.WorkOrderPage.Outcome do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.Components.Card
  alias MataraWeb.WorkOrderPage.OutcomeElements, as: Element

  @long_text 600

  attr :data, :map, required: true

  def outcome(assigns) do
    assigns = assign(assigns, :long?, long?(assigns.data.result))

    ~H"""
    <Card.card
      variant="theme-panel"
      class="wop-outcome"
      id="work-order-outcome"
      aria-labelledby="work-order-outcome-label"
    >
      <h2 id="work-order-outcome-label" class="theme-heading">Outcome</h2>
      <.body :if={@data.status == :accepted} data={@data} long?={@long?} />
      <.reason :if={@data.status == :cancelled} reason={@data.cancel_reason} />
      <Element.note :if={@data.status == :open}>The Work Order has not ended yet.</Element.note>
    </Card.card>
    """
  end

  attr :data, :map, required: true
  attr :long?, :boolean, required: true

  defp body(assigns) do
    ~H"""
    <div :if={@data.result} class="wop-outcome-result" data-long={@long?}>
      <Element.markdown id="work-order-result" text={@data.result} />
      <Element.toggle
        :if={@long?}
        controls="work-order-result"
        more="Show the full result"
        less="Show less"
      />
    </div>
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

  defp long?(nil), do: false

  defp long?(text),
    do: String.length(text) > @long_text or length(String.split(text, "\n")) > 14
end
