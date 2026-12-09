defmodule MataraWeb.Work.WorkOrderLive.Components.Outcome do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.Components.MishkaCard
  alias MataraWeb.Work.WorkOrderLive.Components.WorkItemDetailsElements, as: Details
  alias MataraWeb.Components.Molecules.ExpandableMarkdown
  alias MataraWeb.Work.WorkOrderLive.Components.OutcomeElements, as: Element

  attr :data, :map, required: true

  def outcome(assigns) do
    ~H"""
    <MishkaCard.mishka_card
      variant="theme-panel"
      class="wop-outcome"
      id="work-order-outcome"
      aria-labelledby="work-order-outcome-label"
    >
      <h2 id="work-order-outcome-label" class="theme-heading">Outcome</h2>
      <.delivery :if={@data.status in [:delivered, :accepted]} data={@data} />
      <.reason :if={@data.status == :cancelled} reason={@data.cancel_reason} />
      <.rejected :for={delivery <- @data.rejected} delivery={delivery} />
    </MishkaCard.mishka_card>
    """
  end

  attr :data, :map, required: true

  defp delivery(assigns) do
    ~H"""
    <Element.entry id="work-order-delivery">
      <Element.meta>
        <strong :if={@data.attempt}>Attempt {@data.attempt}</strong>
        <span :if={@data.delivered_at}>
          Delivered <Details.clock at={@data.delivered_at} />
        </span>
        <Element.badge :if={@data.status == :delivered} tone={:waiting}>
          Waiting for your review
        </Element.badge>
        <Element.badge :if={@data.status == :accepted} tone={:accepted}>
          Accepted<span :if={@data.decided_at}><Details.clock at={@data.decided_at} /></span>
        </Element.badge>
      </Element.meta>
      <.body data={@data} />
    </Element.entry>
    """
  end

  attr :delivery, :map, required: true

  defp rejected(assigns) do
    ~H"""
    <Element.entry id={"work-order-rejected-#{@delivery.attempt}"} class="wop-outcome-rejected">
      <Element.meta>
        <strong>Attempt {@delivery.attempt}</strong>
        <span>Delivered <Details.clock at={@delivery.at} /></span>
        <Element.badge tone={:rejected}>
          Rejected <Details.clock at={@delivery.decision.at} />
        </Element.badge>
      </Element.meta>
      <ExpandableMarkdown.expandable_markdown
        :if={@delivery.result}
        id={"work-order-rejected-#{@delivery.attempt}-result"}
        text={@delivery.result}
        more="Show the full result"
        less="Show less"
      />
      <p :if={@delivery.decision.reason} class="theme-label">Why you rejected it</p>
      <Element.quote :if={@delivery.decision.reason}>{@delivery.decision.reason}</Element.quote>
    </Element.entry>
    """
  end

  attr :data, :map, required: true

  defp body(assigns) do
    ~H"""
    <ExpandableMarkdown.expandable_markdown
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
