defmodule MataraWeb.Work.WorkOrderLive.Components.Outcome do
  @moduledoc false
  use Phoenix.Component

  import MataraWeb.Components.MishkaBadge, only: [mishka_badge: 1]
  import MataraWeb.Components.MishkaBlockquote, only: [mishka_blockquote: 1]
  import MataraWeb.Components.MishkaDivider, only: [mishka_divider: 1]
  import MataraWeb.Components.MishkaLayout, only: [mishka_flex: 1]

  import MataraWeb.Components.MishkaTypography,
    only: [mishka_h2: 1, mishka_h3: 1, mishka_p: 1, mishka_strong: 1]

  alias MataraWeb.Components.Atoms
  alias MataraWeb.Components.MishkaCard
  alias MataraWeb.Components.Molecules.ExpandableMarkdown
  alias MataraWeb.Components.Molecules.LinkList

  attr :data, :map, required: true

  def outcome(assigns) do
    ~H"""
    <MishkaCard.mishka_card
      padding="extra_large"
      rounded="medium"
      class="space-y-3 wrap-anywhere"
      id="work-order-outcome"
      aria-labelledby="work-order-outcome-label"
    >
      <.mishka_h2 id="work-order-outcome-label" size="text-lg" font_weight="font-bold">
        Outcome
      </.mishka_h2>
      <.delivery :if={@data.status in [:delivered, :accepted]} data={@data} />
      <.reason :if={@data.status == :cancelled} reason={@data.cancel_reason} />
      <.rejected :for={delivery <- @data.rejected} delivery={delivery} />
    </MishkaCard.mishka_card>
    """
  end

  attr :data, :map, required: true

  defp delivery(assigns) do
    ~H"""
    <section id="work-order-delivery" class="space-y-3">
      <.meta>
        <.mishka_strong :if={@data.attempt} font_weight="font-bold">
          Attempt {@data.attempt}
        </.mishka_strong>
        <span :if={@data.delivered_at}>Delivered <Atoms.moment at={@data.delivered_at} /></span>
        <.mishka_badge
          :if={@data.status == :delivered}
          variant="bordered"
          color="warning"
          rounded="rounded-full"
        >
          Waiting for your review
        </.mishka_badge>
        <.mishka_badge
          :if={@data.status == :accepted}
          variant="bordered"
          color="success"
          rounded="rounded-full"
        >
          Accepted<span :if={@data.decided_at} class="ms-1"><Atoms.moment at={@data.decided_at} /></span>
        </.mishka_badge>
      </.meta>
      <.body data={@data} />
    </section>
    """
  end

  attr :delivery, :map, required: true

  defp rejected(assigns) do
    ~H"""
    <.mishka_divider />
    <section id={"work-order-rejected-#{@delivery.attempt}"} class="space-y-3">
      <.meta>
        <.mishka_strong font_weight="font-bold">Attempt {@delivery.attempt}</.mishka_strong>
        <span>Delivered <Atoms.moment at={@delivery.at} /></span>
        <.mishka_badge variant="bordered" color="natural" rounded="rounded-full">
          Rejected <Atoms.moment at={@delivery.decision.at} />
        </.mishka_badge>
      </.meta>
      <ExpandableMarkdown.expandable_markdown
        :if={@delivery.result}
        id={"work-order-rejected-#{@delivery.attempt}-result"}
        text={@delivery.result}
        more="Show the full result"
        less="Show less"
      />
      <.label :if={@delivery.decision.reason}>Why you rejected it</.label>
      <.reason_quote :if={@delivery.decision.reason}>{@delivery.decision.reason}</.reason_quote>
    </section>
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
    <.mishka_p :if={is_nil(@data.result)} class="text-(--muted)">No result was written.</.mishka_p>
    <section :if={@data.attachments != []} aria-labelledby="work-order-attachments-label">
      <.mishka_h3
        id="work-order-attachments-label"
        size="text-[12.5px]"
        font_weight="font-semibold"
        class="mb-1 text-(--muted)"
      >
        Attachments
      </.mishka_h3>
      <LinkList.link_list links={@data.attachments} />
    </section>
    """
  end

  attr :reason, :string, default: nil

  defp reason(assigns) do
    ~H"""
    <.label>Why it was cancelled</.label>
    <.reason_quote :if={@reason}>{@reason}</.reason_quote>
    <.mishka_p :if={is_nil(@reason)} class="text-(--muted)">No reason was recorded.</.mishka_p>
    """
  end

  slot :inner_block, required: true

  defp meta(assigns) do
    ~H"""
    <.mishka_flex
      align="items-center"
      wrap="flex-wrap"
      gap="gap-x-3 gap-y-1"
      class="text-[13.5px] text-(--muted)"
    >
      {render_slot(@inner_block)}
    </.mishka_flex>
    """
  end

  slot :inner_block, required: true

  defp label(assigns) do
    ~H"""
    <.mishka_p size="text-[12.5px]" font_weight="font-semibold" class="text-(--muted)">
      {render_slot(@inner_block)}
    </.mishka_p>
    """
  end

  slot :inner_block, required: true

  defp reason_quote(assigns) do
    ~H"""
    <.mishka_blockquote variant="base" color="natural" border="medium" hide_icon>
      {render_slot(@inner_block)}
    </.mishka_blockquote>
    """
  end
end
