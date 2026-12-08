defmodule MataraWeb.WorkOrderPage.NeedsYou do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.Components.Card
  alias MataraWeb.WorkOrderPage.Format
  alias MataraWeb.WorkOrderPage.Markdown
  alias MataraWeb.WorkOrderPage.NeedsYouElements, as: Element

  attr :data, :map, required: true
  attr :drafts, :map, default: %{}
  attr :errors, :map, default: %{}

  def needs_you(assigns) do
    ~H"""
    <Element.region id="work-order-needs-you">
      <.ask :for={ask <- @data.asks} ask={ask} draft={@drafts[ask.id]} error={@errors[ask.id]} />
    </Element.region>
    """
  end

  attr :ask, :map, required: true
  attr :draft, :string, default: nil
  attr :error, :string, default: nil

  defp ask(assigns) do
    assigns = assign(assigns, :key, "ask-#{assigns.ask.id}")

    ~H"""
    <Card.card variant="theme-needs-you" class="wop-ask" id={@key} aria-labelledby={"#{@key}-by"}>
      <Element.byline id={"#{@key}-by"}>
        <strong>{@ask.station || "Someone"}</strong> asks · {Format.ago(@ask.age_seconds)}
      </Element.byline>
      <Markdown.markdown id={"#{@key}-text"} text={@ask.text} />
      <.answered :if={@ask.answer} key={@key} answer={@ask.answer} />
      <.pending :if={is_nil(@ask.answer)} key={@key} ask={@ask} draft={@draft} error={@error} />
    </Card.card>
    """
  end

  attr :key, :string, required: true
  attr :answer, :string, required: true

  defp answered(assigns) do
    ~H"""
    <Element.section id={"#{@key}-given"} label="Your answer">
      <Markdown.markdown id={"#{@key}-answer-text"} text={@answer} />
    </Element.section>
    """
  end

  attr :key, :string, required: true
  attr :ask, :map, required: true
  attr :draft, :string, default: nil
  attr :error, :string, default: nil

  defp pending(assigns) do
    ~H"""
    <Element.effect stops?={!!@ask.stopped_title}>
      <span :if={@ask.stopped_title}>
        Stopped until you answer: <strong>{@ask.stopped_title}</strong>
      </span>
      <span :if={!@ask.stopped_title}>No work stops while this waits.</span>
    </Element.effect>
    <Element.form id={"#{@key}-form"} ask_id={@ask.id}>
      <Element.textarea
        id={"#{@key}-answer"}
        value={@draft || ""}
        invalid?={!!@error}
        described_by={@error && "#{@key}-error"}
      />
      <Element.row>
        <Element.submit>Answer</Element.submit>
        <Element.message :if={@error} id={"#{@key}-error"}>{@error}</Element.message>
      </Element.row>
    </Element.form>
    """
  end
end
