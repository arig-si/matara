defmodule MataraWeb.WorkOrderPage.NeedsYou do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.Components.Card
  alias MataraWeb.WorkOrderPage.Format
  alias MataraWeb.WorkOrderPage.Markdown
  alias MataraWeb.WorkOrderPage.NeedsYouElements, as: Element

  import MataraWeb.WorkComponents, only: [usd: 1]

  attr :data, :map, required: true
  attr :drafts, :map, default: %{}
  attr :errors, :map, default: %{}

  def needs_you(assigns) do
    ~H"""
    <Element.region id="work-order-needs-you">
      <.review
        :if={@data.delivery}
        data={@data.delivery}
        draft={@drafts["reject"]}
        error={@errors["reject"]}
        accept_error={@errors["accept"]}
      />
      <.out_of_budget
        :if={@data.out_of_budget}
        data={@data.out_of_budget}
        draft={@drafts["budget"]}
        error={@errors["budget"]}
      />
      <.ask :for={ask <- @data.asks} ask={ask} draft={@drafts[ask.id]} error={@errors[ask.id]} />
    </Element.region>
    """
  end

  attr :data, :map, required: true
  attr :draft, :string, default: nil
  attr :error, :string, default: nil
  attr :accept_error, :string, default: nil

  defp review(assigns) do
    ~H"""
    <Card.card
      variant="theme-needs-you"
      class="wop-ask wop-review"
      id="work-order-review"
      aria-labelledby="work-order-review-title"
    >
      <Element.headline id="work-order-review-title">Delivered. Review the result.</Element.headline>
      <Element.byline>
        <strong>{@data.station || "The Floor"}</strong>
        delivered attempt {@data.attempt} · {Format.ago(
          DateTime.diff(DateTime.utc_now(), @data.returned_at, :second)
        )}. The result is below.
      </Element.byline>
      <Element.accept_form id="work-order-accept-form">
        <Element.row>
          <Element.submit>Accept</Element.submit>
          <Element.message :if={@accept_error} id="work-order-accept-error">
            {@accept_error}
          </Element.message>
        </Element.row>
      </Element.accept_form>
      <Element.reject_form id="work-order-reject-form">
        <Element.reason_field
          id="work-order-reject-reason"
          value={@draft || ""}
          invalid?={!!@error}
          described_by={@error && "work-order-reject-error"}
        />
        <Element.row>
          <Element.secondary_submit>Reject</Element.secondary_submit>
          <Element.message :if={@error} id="work-order-reject-error">{@error}</Element.message>
        </Element.row>
      </Element.reject_form>
    </Card.card>
    """
  end

  attr :data, :map, required: true
  attr :draft, :string, default: nil
  attr :error, :string, default: nil

  defp out_of_budget(assigns) do
    ~H"""
    <Card.card
      variant="theme-needs-you"
      class="wop-ask wop-budget"
      id="work-order-out-of-budget"
      aria-labelledby="work-order-out-of-budget-title"
    >
      <Element.headline id="work-order-out-of-budget-title">
        Out of budget, work has stopped.
      </Element.headline>
      <Element.byline>
        <strong>{usd(@data.spent_nano)}</strong>
        spent of a {usd(@data.budget_nano)} budget<%= if @data.paused_at do %>
          · since <Element.moment at={@data.paused_at} />
        <% end %>
      </Element.byline>
      <Element.effect :if={@data.stopped != []} stops?={true}>
        <span>Stopped unfinished:</span>
        <strong :for={title <- @data.stopped} class="wop-budget-stopped">{title}</strong>
      </Element.effect>
      <Element.budget_form id="work-order-budget-form">
        <Element.money_input
          id="work-order-new-budget"
          value={@draft || ""}
          label="New budget"
          min={String.trim_leading(usd(@data.spent_nano), "$")}
          invalid?={!!@error}
          described_by={@error && "work-order-budget-error"}
        />
        <Element.row>
          <Element.submit>Raise budget</Element.submit>
          <Element.secondary id="work-order-budget-cancel">Cancel</Element.secondary>
          <Element.message :if={@error} id="work-order-budget-error">{@error}</Element.message>
        </Element.row>
      </Element.budget_form>
    </Card.card>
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
