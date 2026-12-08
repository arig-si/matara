defmodule MataraWeb.WorkOrderPage.NeedsYouElements do
  @moduledoc false
  use Phoenix.Component

  alias Phoenix.LiveView.JS

  attr :id, :string, required: true
  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def region(assigns) do
    ~H"""
    <section id={@id} class={["wop-needs-you", @class]} aria-labelledby={"#{@id}-label"} {@rest}>
      <h2 id={"#{@id}-label"} class="theme-heading wop-needs-you-heading">Needs you</h2>
      {render_slot(@inner_block)}
    </section>
    """
  end

  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def byline(assigns) do
    ~H"""
    <p class={["wop-ask-byline", @class]} {@rest}>{render_slot(@inner_block)}</p>
    """
  end

  attr :stops?, :boolean, required: true
  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def effect(assigns) do
    ~H"""
    <p class={["wop-ask-effect", @class]} data-stops={@stops?} {@rest}>
      {render_slot(@inner_block)}
    </p>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def section(assigns) do
    ~H"""
    <section class={["wop-ask-section", @class]} aria-labelledby={"#{@id}-label"}>
      <h3 id={"#{@id}-label"} class="theme-label">{@label}</h3>
      {render_slot(@inner_block)}
    </section>
    """
  end

  attr :id, :string, required: true
  attr :ask_id, :string, required: true
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def form(assigns) do
    ~H"""
    <form
      id={@id}
      class={["wop-ask-form", @class]}
      phx-change="draft_answer"
      phx-submit="answer_ask"
      autocomplete="off"
    >
      <input type="hidden" name="ask_id" value={@ask_id} />
      {render_slot(@inner_block)}
    </form>
    """
  end

  attr :id, :string, required: true
  attr :value, :string, default: ""
  attr :invalid?, :boolean, default: false
  attr :described_by, :string, default: nil

  def textarea(assigns) do
    ~H"""
    <textarea
      id={@id}
      name="answer"
      class="wop-ask-textarea"
      rows="3"
      aria-label="Your answer"
      aria-invalid={@invalid? && "true"}
      aria-describedby={@described_by}
      phx-debounce="300"
    >{@value}</textarea>
    """
  end

  attr :id, :string, required: true
  slot :inner_block, required: true

  def message(assigns) do
    ~H"""
    <p id={@id} class="wop-ask-message" role="alert">{render_slot(@inner_block)}</p>
    """
  end

  slot :inner_block, required: true

  def submit(assigns) do
    ~H"""
    <button type="submit" class="wop-ask-submit" phx-disable-with="Sending…">
      {render_slot(@inner_block)}
    </button>
    """
  end

  slot :inner_block, required: true

  def row(assigns) do
    ~H"""
    <div class="wop-ask-row">{render_slot(@inner_block)}</div>
    """
  end

  attr :id, :string, required: true
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def headline(assigns) do
    ~H"""
    <h3 id={@id} class={["theme-heading wop-budget-headline", @class]}>
      {render_slot(@inner_block)}
    </h3>
    """
  end

  attr :at, DateTime, required: true

  def moment(assigns) do
    ~H"""
    <time datetime={DateTime.to_iso8601(@at)}>{Calendar.strftime(@at, "%b %-d, %H:%M UTC")}</time>
    """
  end

  attr :id, :string, required: true
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def budget_form(assigns) do
    ~H"""
    <form
      id={@id}
      class={["wop-ask-form", @class]}
      phx-change="draft_budget"
      phx-submit="raise_budget"
      autocomplete="off"
    >
      {render_slot(@inner_block)}
    </form>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :value, :string, default: ""
  attr :min, :string, required: true
  attr :invalid?, :boolean, default: false
  attr :described_by, :string, default: nil

  def money_input(assigns) do
    ~H"""
    <label class="wop-budget-field" for={@id}>
      <span class="theme-label">{@label}</span>
      <span class="wop-budget-input-wrap">
        <span class="wop-budget-prefix" aria-hidden="true">$</span>
        <input
          id={@id}
          type="text"
          name="budget"
          value={@value}
          inputmode="decimal"
          class="wop-budget-input"
          placeholder={"More than #{@min}"}
          aria-invalid={@invalid? && "true"}
          aria-describedby={@described_by}
          phx-debounce="300"
        />
      </span>
    </label>
    """
  end

  attr :id, :string, required: true
  attr :rest, :global
  slot :inner_block, required: true

  def secondary(assigns) do
    ~H"""
    <button type="button" id={@id} class="wop-budget-secondary" {@rest}>
      {render_slot(@inner_block)}
    </button>
    """
  end

  attr :id, :string, required: true
  slot :inner_block, required: true

  def accept_form(assigns) do
    ~H"""
    <form id={@id} class="wop-ask-form" phx-submit="accept_delivery">
      {render_slot(@inner_block)}
    </form>
    """
  end

  attr :id, :string, required: true
  slot :inner_block, required: true

  def reject_form(assigns) do
    ~H"""
    <form
      id={@id}
      class="wop-ask-form"
      phx-change="draft_reject"
      phx-submit="reject_delivery"
      autocomplete="off"
    >
      {render_slot(@inner_block)}
    </form>
    """
  end

  attr :id, :string, required: true
  attr :value, :string, default: ""
  attr :invalid?, :boolean, default: false
  attr :described_by, :string, default: nil

  def reason_field(assigns) do
    ~H"""
    <label class="wop-ask-field" for={@id}>
      <span class="theme-label">What should change?</span>
      <textarea
        id={@id}
        name="reason"
        class="wop-ask-textarea"
        rows="3"
        aria-invalid={@invalid? && "true"}
        aria-describedby={@described_by}
        phx-debounce="300"
      >{@value}</textarea>
    </label>
    """
  end

  slot :inner_block, required: true

  def secondary_submit(assigns) do
    ~H"""
    <button type="submit" class="wop-budget-secondary" phx-disable-with="Sending…">
      {render_slot(@inner_block)}
    </button>
    """
  end

  attr :id, :string, required: true
  attr :change, :string, required: true
  attr :submit, :string, required: true
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def text_form(assigns) do
    ~H"""
    <form
      id={@id}
      class={["wop-ask-form", @class]}
      phx-change={@change}
      phx-submit={@submit}
      autocomplete="off"
    >
      {render_slot(@inner_block)}
    </form>
    """
  end

  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :label, :string, required: true
  attr :value, :string, default: ""
  attr :rows, :integer, default: 3
  attr :invalid?, :boolean, default: false
  attr :described_by, :string, default: nil

  def text_area(assigns) do
    ~H"""
    <label class="wop-ask-field" for={@id}>
      <span class="theme-label">{@label}</span>
      <textarea
        id={@id}
        name={@name}
        class="wop-ask-textarea"
        rows={@rows}
        aria-invalid={@invalid? && "true"}
        aria-describedby={@described_by}
        phx-debounce="300"
      >{@value}</textarea>
    </label>
    """
  end

  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :label, :string, required: true
  attr :value, :string, default: ""

  def text_input(assigns) do
    ~H"""
    <label class="wop-ask-field" for={@id}>
      <span class="theme-label">{@label}</span>
      <input
        id={@id}
        type="text"
        name={@name}
        value={@value}
        class="wop-ask-input"
        phx-debounce="300"
      />
    </label>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  slot :inner_block, required: true

  def disclosure(assigns) do
    ~H"""
    <details id={@id} class="wop-ask-disclosure" phx-mounted={JS.ignore_attributes("open")}>
      <summary class="theme-link">{@label}</summary>
      <div class="wop-ask-disclosure-body">{render_slot(@inner_block)}</div>
    </details>
    """
  end

  attr :class, :any, default: nil
  slot :inner_block, required: true

  def danger_submit(assigns) do
    ~H"""
    <button
      type="submit"
      class={["wop-ask-submit", "wop-ask-danger", @class]}
      phx-disable-with="Cancelling…"
    >
      {render_slot(@inner_block)}
    </button>
    """
  end
end
