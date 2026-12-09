defmodule MataraWeb.Work.WorkOrderLive.Components.Request do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.Components.MishkaCard
  alias MataraWeb.Components.Molecules.ExpandableMarkdown
  alias MataraWeb.Components.Atoms.Markdown
  alias MataraWeb.Work.WorkOrderLive.Components.RequestElements, as: Element

  attr :data, :map, required: true
  attr :last?, :boolean, default: false

  def request(assigns) do
    ~H"""
    <MishkaCard.mishka_card
      variant="theme-panel"
      class="wop-request"
      id="work-order-request"
      aria-labelledby="work-order-request-label"
    >
      <h2 id="work-order-request-label" class="theme-heading">Request</h2>
      <ExpandableMarkdown.expandable_markdown
        :if={@data.text}
        id="work-order-request-text"
        text={@data.text}
        more="Show the full request"
        less="Show less"
        cut={if @last?, do: "generous", else: "short"}
      />
      <Element.section
        :if={@data.understanding}
        id="work-order-understanding"
        label="The Floor's understanding"
      >
        <Markdown.markdown id="work-order-understanding-text" text={@data.understanding} />
      </Element.section>
      <Element.history
        :if={@data.rounds != []}
        id="work-order-request-history"
        label={history_label(@data.rounds)}
      >
        <.earlier :for={round <- @data.rounds} round={round} />
      </Element.history>
    </MishkaCard.mishka_card>
    """
  end

  attr :round, :map, required: true

  defp earlier(assigns) do
    assigns = assign(assigns, :key, "work-order-round-#{assigns.round.round}")

    ~H"""
    <Element.exchange
      id={"#{@key}-floor"}
      label={"Round #{@round.round} of #{@round.rounds}, the Floor · #{stamp(@round.at)}"}
    >
      <Markdown.markdown id={"#{@key}-floor-text"} text={@round.text || ""} />
    </Element.exchange>
    <Element.exchange id={"#{@key}-reply"} label={"Your reply · #{stamp(@round.reply.at)}"}>
      <Markdown.markdown id={"#{@key}-reply-text"} text={@round.reply.text || ""} />
    </Element.exchange>
    """
  end

  defp history_label([_]), do: "Earlier round with the Floor"
  defp history_label(rounds), do: "#{length(rounds)} earlier rounds with the Floor"

  defp stamp(at), do: Calendar.strftime(at, "%b %-d, %H:%M UTC")
end
