defmodule MataraWeb.Work.WorkOrderLive.Components.NeedsYou do
  @moduledoc false
  use Phoenix.Component

  import MataraWeb.Components.MishkaAlert, only: [mishka_alert: 1]
  import MataraWeb.Components.MishkaButton, only: [mishka_button: 1]
  import MataraWeb.Components.MishkaCollapse, only: [mishka_collapse: 1]
  import MataraWeb.Components.MishkaLayout, only: [mishka_flex: 1]
  import MataraWeb.Components.MishkaTypography, only: [mishka_h2: 1, mishka_h3: 1, mishka_p: 1]
  import MataraWeb.WorkComponents, only: [usd: 1]

  alias MataraWeb.Components.Atoms
  alias MataraWeb.Components.Atoms.Markdown
  alias MataraWeb.Components.MishkaCard
  alias MataraWeb.Components.MishkaTextareaField
  alias MataraWeb.Components.MishkaTextField
  alias MataraWeb.Work.WorkOrderLive.Format

  attr :data, :map, required: true
  attr :drafts, :map, default: %{}
  attr :errors, :map, default: %{}
  attr :cancelling?, :boolean, default: false
  attr :changing_budget?, :boolean, default: false
  attr :budget, :map, default: nil

  def needs_you(assigns) do
    ~H"""
    <.region id="work-order-needs-you">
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
    </.region>
    """
  end

  attr :draft, :string, default: nil
  attr :error, :string, default: nil

  defp cancel_confirm(assigns) do
    ~H"""
    <MishkaCard.mishka_card
      variant="bordered"
      color="warning"
      padding="extra_large"
      rounded="medium"
      class="space-y-3"
      id="work-order-cancel-confirm"
      aria-labelledby="work-order-cancel-confirm-title"
    >
      <.headline id="work-order-cancel-confirm-title">
        Cancel this Work Order?
      </.headline>
      <.byline>
        Work stops and the Work Order ends as cancelled. This cannot be undone.
      </.byline>
      <.text_form
        id="work-order-cancel-form"
        change="draft_cancel"
        submit="cancel_work_order"
      >
        <.text_area
          id="work-order-cancel-reason"
          name="reason"
          label="Reason (optional)"
          value={@draft || ""}
          invalid?={!!@error}
          described_by={@error && "work-order-cancel-error"}
        />
        <.row>
          <.danger_submit>Cancel the Work Order</.danger_submit>
          <.secondary id="work-order-cancel-keep" phx-click="keep_work_order">
            Keep it
          </.secondary>
          <.message :if={@error} id="work-order-cancel-error">{@error}</.message>
        </.row>
      </.text_form>
    </MishkaCard.mishka_card>
    """
  end

  attr :data, :map, required: true
  attr :drafts, :map, required: true
  attr :error, :string, default: nil

  defp pushed_back(assigns) do
    ~H"""
    <MishkaCard.mishka_card
      variant="bordered"
      color="warning"
      padding="extra_large"
      rounded="medium"
      class="space-y-3"
      id="work-order-pushed-back"
      aria-labelledby="work-order-pushed-back-title"
    >
      <.headline id="work-order-pushed-back-title">
        Pushed back. The Floor needs more from you.
      </.headline>
      <.byline>
        <strong>{@data.station}</strong>
        pushed this back{" · "}<Atoms.moment at={@data.at} />{" · "}round {@data.round} of {@data.rounds}
      </.byline>
      <Markdown.markdown id="work-order-pushed-back-text" text={@data.text || ""} />
      <.text_form
        id="work-order-amend-form"
        change="draft_amend"
        submit="amend_request"
      >
        <.text_area
          id="work-order-amend-reply"
          name="reply"
          label="Your reply"
          value={@drafts["amend_reply"] || ""}
          invalid?={!!@error}
          described_by={@error && "work-order-amend-error"}
        />
        <.disclosure id="work-order-amend-edit" label="Edit the request">
          <.text_input
            id="work-order-amend-title"
            name="title"
            label="Title"
            value={@drafts["amend_title"] || @data.title}
          />
          <.text_area
            id="work-order-amend-request"
            name="request"
            label="Request"
            rows={8}
            value={@drafts["amend_request"] || @data.request || ""}
          />
        </.disclosure>
        <.row>
          <.submit>Send back to the Floor</.submit>
          <.message :if={@error} id="work-order-amend-error">{@error}</.message>
        </.row>
      </.text_form>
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
      variant="bordered"
      color="warning"
      padding="extra_large"
      rounded="medium"
      class="space-y-3"
      id="work-order-review"
      aria-labelledby="work-order-review-title"
    >
      <.headline id="work-order-review-title">Delivered. Review the result.</.headline>
      <.byline>
        <strong>{@data.station || "The Floor"}</strong>
        delivered attempt {@data.attempt} · {Format.ago(
          DateTime.diff(DateTime.utc_now(), @data.returned_at, :second)
        )}. The result is below.
      </.byline>
      <.accept_form id="work-order-accept-form">
        <.row>
          <.submit>Accept</.submit>
          <.message :if={@accept_error} id="work-order-accept-error">
            {@accept_error}
          </.message>
        </.row>
      </.accept_form>
      <.reject_form id="work-order-reject-form">
        <.reason_field
          id="work-order-reject-reason"
          value={@draft || ""}
          invalid?={!!@error}
          described_by={@error && "work-order-reject-error"}
        />
        <.row>
          <.secondary_submit>Reject</.secondary_submit>
          <.message :if={@error} id="work-order-reject-error">{@error}</.message>
        </.row>
      </.reject_form>
    </MishkaCard.mishka_card>
    """
  end

  attr :data, :map, required: true
  attr :draft, :string, default: nil
  attr :error, :string, default: nil

  defp out_of_budget(assigns) do
    ~H"""
    <MishkaCard.mishka_card
      variant="bordered"
      color="warning"
      padding="extra_large"
      rounded="medium"
      class="space-y-3"
      id="work-order-out-of-budget"
      aria-labelledby="work-order-out-of-budget-title"
    >
      <.headline id="work-order-out-of-budget-title">
        Out of budget, work has stopped.
      </.headline>
      <.byline>
        <strong>{usd(@data.spent_nano)}</strong>
        spent of a {usd(@data.budget_nano)} budget<%= if @data.paused_at do %>
          · since <Atoms.moment at={@data.paused_at} />
        <% end %>
      </.byline>
      <.effect :if={@data.stopped != []} stops?={true}>
        <span>Stopped unfinished:</span>
        <strong :for={title <- @data.stopped}>{title}</strong>
      </.effect>
      <.budget_form
        spent_nano={@data.spent_nano}
        draft={@draft}
        error={@error}
        submit_label="Raise budget"
      >
        <.secondary id="work-order-budget-cancel" phx-click="start_cancel">
          Cancel
        </.secondary>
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
      variant="bordered"
      color="warning"
      padding="extra_large"
      rounded="medium"
      class="space-y-3"
      id="work-order-change-budget-card"
      aria-labelledby="work-order-change-budget-title"
    >
      <.headline id="work-order-change-budget-title">Change the budget</.headline>
      <.byline>
        <strong>{usd(@data.spent_nano)}</strong> spent of a {usd(@data.budget_nano)} budget
      </.byline>
      <.budget_form
        spent_nano={@data.spent_nano}
        draft={@draft}
        error={@error}
        submit_label="Change budget"
      >
        <.secondary id="work-order-change-budget-keep" phx-click="keep_budget">
          Keep it
        </.secondary>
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
    <.budget_form_element id="work-order-budget-form">
      <.money_input
        id="work-order-new-budget"
        value={@draft || ""}
        label="New budget"
        min={String.trim_leading(usd(@spent_nano), "$")}
        invalid?={!!@error}
        described_by={@error && "work-order-budget-error"}
      />
      <.row>
        <.submit>{@submit_label}</.submit>
        {render_slot(@inner_block)}
        <.message :if={@error} id="work-order-budget-error">{@error}</.message>
      </.row>
    </.budget_form_element>
    """
  end

  attr :ask, :map, required: true
  attr :draft, :string, default: nil
  attr :error, :string, default: nil

  defp ask(assigns) do
    assigns = assign(assigns, :key, "ask-#{assigns.ask.id}")

    ~H"""
    <MishkaCard.mishka_card
      variant="bordered"
      color="warning"
      padding="extra_large"
      rounded="medium"
      class="space-y-3"
      id={@key}
      aria-labelledby={"#{@key}-by"}
    >
      <.byline id={"#{@key}-by"}>
        <strong>{@ask.station || "Someone"}</strong> asks · {Format.ago(@ask.age_seconds)}
      </.byline>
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
    <.field_section id={"#{@key}-given"} label="Your answer">
      <Markdown.markdown id={"#{@key}-answer-text"} text={@answer} />
    </.field_section>
    """
  end

  attr :key, :string, required: true
  attr :ask, :map, required: true
  attr :draft, :string, default: nil
  attr :error, :string, default: nil

  defp pending(assigns) do
    ~H"""
    <.effect stops?={!!@ask.stopped_title}>
      <span :if={@ask.stopped_title}>
        Stopped until you answer: <strong>{@ask.stopped_title}</strong>
      </span>
      <span :if={!@ask.stopped_title}>No work stops while this waits.</span>
    </.effect>
    <.answer_form id={"#{@key}-form"} ask_id={@ask.id}>
      <.answer_field
        id={"#{@key}-answer"}
        value={@draft || ""}
        invalid?={!!@error}
        described_by={@error && "#{@key}-error"}
      />
      <.row>
        <.submit>Answer</.submit>
        <.message :if={@error} id={"#{@key}-error"}>{@error}</.message>
      </.row>
    </.answer_form>
    """
  end

  attr :id, :string, required: true
  slot :inner_block, required: true

  defp region(assigns) do
    ~H"""
    <section
      id={@id}
      class="grid gap-(--panel-gap) min-w-0 scroll-mt-20"
      aria-labelledby={"#{@id}-label"}
    >
      <.mishka_h2 id={"#{@id}-label"} size="text-lg" font_weight="font-bold">Needs you</.mishka_h2>
      {render_slot(@inner_block)}
    </section>
    """
  end

  attr :id, :string, default: nil
  slot :inner_block, required: true

  defp byline(assigns) do
    ~H"""
    <.mishka_p
      id={@id}
      size="text-[13px]"
      class="text-(--muted) [&_strong]:text-base [&_strong]:text-(--text)"
    >
      {render_slot(@inner_block)}
    </.mishka_p>
    """
  end

  attr :id, :string, required: true
  slot :inner_block, required: true

  defp headline(assigns) do
    ~H"""
    <.mishka_h3 id={@id} size="text-xl" font_weight="font-bold">
      {render_slot(@inner_block)}
    </.mishka_h3>
    """
  end

  attr :stops?, :boolean, required: true
  slot :inner_block, required: true

  defp effect(assigns) do
    ~H"""
    <.mishka_alert
      kind={if @stops?, do: :warning, else: :natural}
      variant="bordered"
      size="small"
      padding="extra_small"
    >
      {render_slot(@inner_block)}
    </.mishka_alert>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  slot :inner_block, required: true

  defp field_section(assigns) do
    ~H"""
    <section class="space-y-1.5" aria-labelledby={"#{@id}-label"}>
      <.mishka_h3
        id={"#{@id}-label"}
        size="text-[12.5px]"
        font_weight="font-semibold"
        class="text-(--muted)"
      >
        {@label}
      </.mishka_h3>
      {render_slot(@inner_block)}
    </section>
    """
  end

  attr :id, :string, required: true
  attr :ask_id, :string, required: true
  slot :inner_block, required: true

  defp answer_form(assigns) do
    ~H"""
    <form
      id={@id}
      class="space-y-2"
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

  defp answer_field(assigns) do
    ~H"""
    <MishkaTextareaField.mishka_textarea_field
      id={@id}
      name="answer"
      rounded="small"
      rows="3"
      value={@value}
      aria-label="Your answer"
      aria-invalid={@invalid? && "true"}
      aria-describedby={@described_by}
      phx-debounce="300"
    />
    """
  end

  slot :inner_block, required: true

  defp row(assigns) do
    ~H"""
    <.mishka_flex align="items-center" wrap="flex-wrap" gap="gap-x-3.5 gap-y-2.5">
      {render_slot(@inner_block)}
    </.mishka_flex>
    """
  end

  attr :id, :string, required: true
  slot :inner_block, required: true

  defp message(assigns) do
    ~H"""
    <.mishka_alert
      id={@id}
      kind={:danger}
      variant="bordered"
      size="small"
      padding="extra_small"
      class="w-auto"
    >
      {render_slot(@inner_block)}
    </.mishka_alert>
    """
  end

  slot :inner_block, required: true

  defp submit(assigns) do
    ~H"""
    <.mishka_button
      type="submit"
      variant="default"
      color="primary"
      rounded="rounded-control"
      phx-disable-with="Sending…"
    >
      {render_slot(@inner_block)}
    </.mishka_button>
    """
  end

  slot :inner_block, required: true

  defp danger_submit(assigns) do
    ~H"""
    <.mishka_button
      type="submit"
      variant="default"
      color="danger"
      rounded="rounded-control"
      phx-disable-with="Cancelling…"
    >
      {render_slot(@inner_block)}
    </.mishka_button>
    """
  end

  attr :id, :string, required: true
  attr :rest, :global
  slot :inner_block, required: true

  defp secondary(assigns) do
    ~H"""
    <.mishka_button
      id={@id}
      type="button"
      variant="outline"
      color="natural"
      rounded="rounded-control"
      {@rest}
    >
      {render_slot(@inner_block)}
    </.mishka_button>
    """
  end

  slot :inner_block, required: true

  defp secondary_submit(assigns) do
    ~H"""
    <.mishka_button
      type="submit"
      variant="outline"
      color="natural"
      rounded="rounded-control"
      phx-disable-with="Sending…"
    >
      {render_slot(@inner_block)}
    </.mishka_button>
    """
  end

  attr :id, :string, required: true
  attr :change, :string, required: true
  attr :submit, :string, required: true
  slot :inner_block, required: true

  defp text_form(assigns) do
    ~H"""
    <form id={@id} class="space-y-2" phx-change={@change} phx-submit={@submit} autocomplete="off">
      {render_slot(@inner_block)}
    </form>
    """
  end

  attr :id, :string, required: true
  slot :inner_block, required: true

  defp budget_form_element(assigns) do
    ~H"""
    <form
      id={@id}
      class="space-y-2"
      phx-change="draft_budget"
      phx-submit="raise_budget"
      autocomplete="off"
    >
      {render_slot(@inner_block)}
    </form>
    """
  end

  attr :id, :string, required: true
  slot :inner_block, required: true

  defp accept_form(assigns) do
    ~H"""
    <form id={@id} class="space-y-2" phx-submit="accept_delivery">
      {render_slot(@inner_block)}
    </form>
    """
  end

  attr :id, :string, required: true
  slot :inner_block, required: true

  defp reject_form(assigns) do
    ~H"""
    <form
      id={@id}
      class="space-y-2"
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

  defp reason_field(assigns) do
    ~H"""
    <MishkaTextareaField.mishka_textarea_field
      id={@id}
      name="reason"
      rounded="small"
      label="What should change?"
      rows="3"
      value={@value}
      aria-invalid={@invalid? && "true"}
      aria-describedby={@described_by}
      phx-debounce="300"
    />
    """
  end

  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :label, :string, required: true
  attr :value, :string, default: ""
  attr :rows, :integer, default: 3
  attr :invalid?, :boolean, default: false
  attr :described_by, :string, default: nil

  defp text_area(assigns) do
    ~H"""
    <MishkaTextareaField.mishka_textarea_field
      id={@id}
      name={@name}
      rounded="small"
      label={@label}
      rows={@rows}
      value={@value}
      aria-invalid={@invalid? && "true"}
      aria-describedby={@described_by}
      phx-debounce="300"
    />
    """
  end

  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :label, :string, required: true
  attr :value, :string, default: ""

  defp text_input(assigns) do
    ~H"""
    <MishkaTextField.mishka_text_field
      id={@id}
      name={@name}
      rounded="small"
      label={@label}
      value={@value}
      phx-debounce="300"
    />
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :value, :string, default: ""
  attr :min, :string, required: true
  attr :invalid?, :boolean, default: false
  attr :described_by, :string, default: nil

  defp money_input(assigns) do
    ~H"""
    <MishkaTextField.mishka_text_field
      id={@id}
      name="budget"
      class="max-w-[280px]"
      rounded="small"
      label={@label}
      value={@value}
      placeholder={"More than #{@min}"}
      inputmode="decimal"
      aria-invalid={@invalid? && "true"}
      aria-describedby={@described_by}
      phx-debounce="300"
    >
      <:start_section><span aria-hidden="true">$</span></:start_section>
    </MishkaTextField.mishka_text_field>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  slot :inner_block, required: true

  defp disclosure(assigns) do
    ~H"""
    <.mishka_collapse id={@id}>
      <:trigger>
        <.mishka_button
          type="button"
          variant="transparent"
          color="primary"
          size="small"
          rounded="rounded-control"
        >
          {@label}
        </.mishka_button>
      </:trigger>
      <div class="space-y-2.5 pt-2.5">{render_slot(@inner_block)}</div>
    </.mishka_collapse>
    """
  end
end
