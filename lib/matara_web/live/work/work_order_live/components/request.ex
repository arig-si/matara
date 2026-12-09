defmodule MataraWeb.Work.WorkOrderLive.Components.Request do
  @moduledoc false
  use Phoenix.Component

  import MataraWeb.Components.MishkaChat, only: [mishka_chat: 1, mishka_chat_section: 1]
  import MataraWeb.Components.MishkaCollapse, only: [mishka_collapse: 1]
  import MataraWeb.Components.MishkaDivider, only: [mishka_divider: 1]
  import MataraWeb.Components.MishkaTypography, only: [mishka_h2: 1, mishka_h3: 1, mishka_h4: 1]

  alias MataraWeb.Components.Atoms.Markdown
  alias MataraWeb.Components.MishkaButton
  alias MataraWeb.Components.MishkaCard
  alias MataraWeb.Components.Molecules.ExpandableMarkdown

  attr :data, :map, required: true
  attr :last?, :boolean, default: false

  def request(assigns) do
    ~H"""
    <MishkaCard.mishka_card
      padding="extra_large"
      rounded="medium"
      class="space-y-3 wrap-anywhere"
      id="work-order-request"
      aria-labelledby="work-order-request-label"
    >
      <.mishka_h2 id="work-order-request-label" size="text-lg" font_weight="font-bold">
        Request
      </.mishka_h2>
      <ExpandableMarkdown.expandable_markdown
        :if={@data.text}
        id="work-order-request-text"
        text={@data.text}
        more="Show the full request"
        less="Show less"
        cut={if @last?, do: "generous", else: "short"}
      />
      <section :if={@data.understanding} aria-labelledby="work-order-understanding-label">
        <.mishka_divider margin="medium" />
        <.mishka_h3
          id="work-order-understanding-label"
          size="text-[12.5px]"
          font_weight="font-semibold"
          class="mb-1.5 text-(--muted)"
        >
          The Floor's understanding
        </.mishka_h3>
        <Markdown.markdown id="work-order-understanding-text" text={@data.understanding} />
      </section>
      <.history :if={@data.rounds != []} rounds={@data.rounds} />
    </MishkaCard.mishka_card>
    """
  end

  attr :rounds, :list, required: true

  defp history(assigns) do
    ~H"""
    <.mishka_divider margin="medium" />
    <.mishka_collapse id="work-order-request-history">
      <:trigger>
        <MishkaButton.mishka_button
          type="button"
          variant="transparent"
          color="primary"
          size="small"
          rounded="rounded-control"
        >
          {history_label(@rounds)}
        </MishkaButton.mishka_button>
      </:trigger>
      <div class="space-y-3 pt-3">
        <.earlier :for={round <- @rounds} round={round} />
      </div>
    </.mishka_collapse>
    """
  end

  attr :round, :map, required: true

  defp earlier(assigns) do
    assigns = assign(assigns, :key, "work-order-round-#{assigns.round.round}")

    ~H"""
    <.exchange
      id={"#{@key}-floor"}
      label={"Round #{@round.round} of #{@round.rounds}, the Floor · #{stamp(@round.at)}"}
      text={@round.text || ""}
      position="normal"
    />
    <.exchange
      id={"#{@key}-reply"}
      label={"Your reply · #{stamp(@round.reply.at)}"}
      text={@round.reply.text || ""}
      position="flipped"
    />
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :text, :string, required: true
  attr :position, :string, required: true

  defp exchange(assigns) do
    ~H"""
    <.mishka_chat id={@id} position={@position} variant="bordered" padding="small" size="small">
      <.mishka_chat_section class="min-w-0 space-y-1" aria-labelledby={"#{@id}-label"}>
        <.mishka_h4
          id={"#{@id}-label"}
          size="text-xs"
          font_weight="font-semibold"
          class="text-(--muted)"
        >
          {@label}
        </.mishka_h4>
        <Markdown.markdown id={"#{@id}-text"} text={@text} />
      </.mishka_chat_section>
    </.mishka_chat>
    """
  end

  defp history_label([_]), do: "Earlier round with the Floor"
  defp history_label(rounds), do: "#{length(rounds)} earlier rounds with the Floor"

  defp stamp(at), do: Calendar.strftime(at, "%b %-d, %H:%M UTC")
end
