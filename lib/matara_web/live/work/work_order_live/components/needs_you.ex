defmodule MataraWeb.Work.WorkOrderLive.Components.NeedsYou do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.Components.MishkaCard
  alias MataraWeb.Work.WorkOrderLive.Format
  alias MataraWeb.Components.Atoms
  alias MataraWeb.Components.Atoms.Markdown
  alias MataraWeb.Work.WorkOrderLive.Components.NeedsYouElements, as: Element

  import MataraWeb.WorkComponents, only: [usd: 1]

  attr :data, :map, required: true
  attr :drafts, :map, default: %{}
  attr :errors, :map, default: %{}
  attr :cancelling?, :boolean, default: false
  attr :changing_budget?, :boolean, default: false
  attr :budget, :map, default: nil

  def needs_you(assigns) do
    ~H"""
    <Element.region id="work-order-needs-you">
      <.cancel_confirm :if={@cancelling?} draft={@drafts["cancel"]} error={@errors["cancel"]} />
      <.change_budget
        :if={(@changing_budget? and @budget) && is_nil(@data.out_of_budget)}
        data={@budget}
        draft={@drafts["budget"]}
        error={@errors["budget"]}
      />
      <.pushed_back
        :if={@data.pushed_back}
        data={@data.pushed_back}
        drafts={@drafts}
        error={@errors["amend"]}
      />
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

  attr :draft, :string, default: nil
  attr :error, :string, default: nil

  defp cancel_confirm(assigns) do
    ~H"""
    <MishkaCard.mishka_card
      variant="theme-needs-you"
      class="wop-ask wop-cancel"
      id="work-order-cancel-confirm"
      aria-labelledby="work-order-cancel-confirm-title"
    >
      <Element.headline id="work-order-cancel-confirm-title">
        Cancel this Work Order?
      </Element.headline>
      <Element.byline>
        Work stops and the Work Order ends as cancelled. This cannot be undone.
      </Element.byline>
      <Element.text_form
        id="work-order-cancel-form"
        change="draft_cancel"
        submit="cancel_work_order"
      >
        <Element.text_area
          id="work-order-cancel-reason"
          name="reason"
          label="Reason (optional)"
          value={@draft || ""}
          invalid?={!!@error}
          described_by={@error && "work-order-cancel-error"}
        />
        <Element.row>
          <Element.danger_submit>Cancel the Work Order</Element.danger_submit>
          <Element.secondary id="work-order-cancel-keep" phx-click="keep_work_order">
            Keep it
          </Element.secondary>
          <Element.message :if={@error} id="work-order-cancel-error">{@error}</Element.message>
        </Element.row>
      </Element.text_form>
    </MishkaCard.mishka_card>
    """
  end

  attr :data, :map, required: true
  attr :drafts, :map, required: true
  attr :error, :string, default: nil

  defp pushed_back(assigns) do
    ~H"""
    <MishkaCard.mishka_card
      variant="theme-needs-you"
      class="wop-ask wop-pushed-back"
      id="work-order-pushed-back"
      aria-labelledby="work-order-pushed-back-title"
    >
      <Element.headline id="work-order-pushed-back-title">
        Pushed back. The Floor needs more from you.
      </Element.headline>
      <Element.byline>
        <strong>{@data.station}</strong>
        pushed this back{" · "}<Atoms.moment at={@data.at} />{" · "}round {@data.round} of {@data.rounds}
      </Element.byline>
      <Markdown.markdown id="work-order-pushed-back-text" text={@data.text || ""} />
      <Element.text_form
        id="work-order-amend-form"
        change="draft_amend"
        submit="amend_request"
      >
        <Element.text_area
          id="work-order-amend-reply"
          name="reply"
          label="Your reply"
          value={@drafts["amend_reply"] || ""}
          invalid?={!!@error}
          described_by={@error && "work-order-amend-error"}
        />
        <Element.disclosure id="work-order-amend-edit" label="Edit the request">
          <Element.text_input
            id="work-order-amend-title"
            name="title"
            label="Title"
            value={@drafts["amend_title"] || @data.title}
          />
          <Element.text_area
            id="work-order-amend-request"
            name="request"
            label="Request"
            rows={8}
            value={@drafts["amend_request"] || @data.request || ""}
          />
        </Element.disclosure>
        <Element.row>
          <Element.submit>Send back to the Floor</Element.submit>
          <Element.message :if={@error} id="work-order-amend-error">{@error}</Element.message>
        </Element.row>
      </Element.text_form>
    </MishkaCard.mishka_card>
    """
  end

  attr :data, :map, required: true
  attr :draft, :string, default: nil
  attr :error, :string, default: nil
  attr :accept_error, :string, default: nil

  defp review(assigns) do
    ~H"""
    <MishkaCard.mishka_card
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
    </MishkaCard.mishka_card>
    """
  end

  attr :data, :map, required: true
  attr :draft, :string, default: nil
  attr :error, :string, default: nil

  defp out_of_budget(assigns) do
    ~H"""
    <MishkaCard.mishka_card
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
          · since <Atoms.moment at={@data.paused_at} />
        <% end %>
      </Element.byline>
      <Element.effect :if={@data.stopped != []} stops?={true}>
        <span>Stopped unfinished:</span>
        <strong :for={title <- @data.stopped} class="wop-budget-stopped">{title}</strong>
      </Element.effect>
      <.budget_form
        spent_nano={@data.spent_nano}
        draft={@draft}
        error={@error}
        submit_label="Raise budget"
      >
        <Element.secondary id="work-order-budget-cancel" phx-click="start_cancel">
          Cancel
        </Element.secondary>
      </.budget_form>
    </MishkaCard.mishka_card>
    """
  end

  attr :data, :map, required: true
  attr :draft, :string, default: nil
  attr :error, :string, default: nil

  defp change_budget(assigns) do
    ~H"""
    <MishkaCard.mishka_card
      variant="theme-needs-you"
      class="wop-ask wop-budget"
      id="work-order-change-budget-card"
      aria-labelledby="work-order-change-budget-title"
    >
      <Element.headline id="work-order-change-budget-title">Change the budget</Element.headline>
      <Element.byline>
        <strong>{usd(@data.spent_nano)}</strong> spent of a {usd(@data.budget_nano)} budget
      </Element.byline>
      <.budget_form
        spent_nano={@data.spent_nano}
        draft={@draft}
        error={@error}
        submit_label="Change budget"
      >
        <Element.secondary id="work-order-change-budget-keep" phx-click="keep_budget">
          Keep it
        </Element.secondary>
      </.budget_form>
    </MishkaCard.mishka_card>
    """
  end

  attr :spent_nano, :integer, required: true
  attr :draft, :string, default: nil
  attr :error, :string, default: nil
  attr :submit_label, :string, required: true
  slot :inner_block, required: true

  defp budget_form(assigns) do
    ~H"""
    <Element.budget_form id="work-order-budget-form">
      <Element.money_input
        id="work-order-new-budget"
        value={@draft || ""}
        label="New budget"
        min={String.trim_leading(usd(@spent_nano), "$")}
        invalid?={!!@error}
        described_by={@error && "work-order-budget-error"}
      />
      <Element.row>
        <Element.submit>{@submit_label}</Element.submit>
        {render_slot(@inner_block)}
        <Element.message :if={@error} id="work-order-budget-error">{@error}</Element.message>
      </Element.row>
    </Element.budget_form>
    """
  end

  attr :ask, :map, required: true
  attr :draft, :string, default: nil
  attr :error, :string, default: nil

  defp ask(assigns) do
    assigns = assign(assigns, :key, "ask-#{assigns.ask.id}")

    ~H"""
    <MishkaCard.mishka_card
      variant="theme-needs-you"
      class="wop-ask"
      id={@key}
      aria-labelledby={"#{@key}-by"}
    >
      <Element.byline id={"#{@key}-by"}>
        <strong>{@ask.station || "Someone"}</strong> asks · {Format.ago(@ask.age_seconds)}
      </Element.byline>
      <Markdown.markdown id={"#{@key}-text"} text={@ask.text} />
      <.answered :if={@ask.answer} key={@key} answer={@ask.answer} />
      <.pending :if={is_nil(@ask.answer)} key={@key} ask={@ask} draft={@draft} error={@error} />
    </MishkaCard.mishka_card>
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
