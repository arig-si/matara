defmodule MataraWeb.OrderComponents do
  @moduledoc false
  use MataraWeb, :html

  alias MataraWeb.Components.{Accordion, Button, Card, TextareaField, TextField}

  import MataraWeb.WorkComponents,
    only: [state_bead: 1, visible_hold?: 1, usd: 1]

  @legend ~w(in_handoff in_work in_review held accepted)
  @bead_order ~w(accepted held pushed_back paused in_review in_work in_handoff)

  def state_label("in_review"), do: "returned, being reviewed"
  def state_label(state), do: String.replace(state, "_", " ")

  def work_status_label(_state, true), do: "waiting for an approval"
  def work_status_label(state, false), do: state_label(state)

  def display_state(item), do: if(visible_hold?(item), do: "held", else: item.state)

  def order_date(at), do: Calendar.strftime(at, "%b %-d, %Y at %H:%M UTC")

  def elapsed(at) do
    minutes = max(0, div(NaiveDateTime.diff(NaiveDateTime.utc_now(), at), 60))

    cond do
      minutes < 1 -> "less than a minute"
      minutes < 60 -> "#{minutes} min"
      minutes < 1440 -> "#{div(minutes, 60)} h"
      true -> "#{div(minutes, 1440)} d"
    end
  end

  attr :floor, :map, required: true

  def floor_link(assigns) do
    ~H"""
    <.link navigate={~p"/floors" <> "#floor-#{@floor.id}"} class="theme-link">{@floor.name}</.link>
    """
  end

  attr :choice, :any, required: true
  attr :item, :map, required: true

  def action_editor(assigns) do
    {action, label} = assigns.choice

    form =
      to_form(Map.new([:title, :request, :acceptance], &{to_string(&1), assigns.item[&1] || ""}),
        id: "root-#{action}"
      )

    assigns = assign(assigns, action: action, label: label, form: form)

    ~H"""
    <Card.card
      variant="theme-panel"
      aria-labelledby="order-action-heading"
      class="order-action-editor"
    >
      <h2 id="order-action-heading" class="theme-heading" tabindex="-1" phx-mounted={JS.focus()}>
        {@label}
      </h2>
      <.form for={@form} id={"root-#{@action}"} phx-submit="work_action" class="space-y-3">
        <input type="hidden" name="action" value={@action} />
        <%= case @action do %>
          <% "amend" -> %>
            <TextField.text_field field={@form[:title]} label="Title" maxlength="1000" required />
            <TextareaField.textarea_field
              field={@form[:request]}
              label="Request"
              maxlength="100000"
              required
              rows="3"
            />
            <label class="flex items-center gap-2">
              <input type="checkbox" name="edit_acceptance" value="true" /> Change acceptance
            </label>
            <TextareaField.textarea_field
              field={@form[:acceptance]}
              label="Acceptance"
              maxlength="100000"
              rows="3"
            />
            <TextareaField.textarea_field
              field={@form[:reply]}
              label="Reply"
              maxlength="100000"
              required
              rows="3"
            />
          <% selected when selected in ["reject", "cancel", "retry"] -> %>
            <TextareaField.textarea_field
              field={@form[:reason]}
              label={if selected == "reject", do: "Reason", else: "Reason (optional)"}
              required={selected == "reject"}
              maxlength="100000"
              rows="3"
            />
          <% "change_budget" -> %>
            <p :if={@item.state == "paused"}>
              Raise the budget above the current spend of {usd(@item.spent_nano)} to resume.
            </p>
            <TextField.text_field
              field={@form[:delta_dollars]}
              label="Change in dollars"
              required
            />
          <% "change_profile" -> %>
            <TextField.text_field
              field={@form[:profile]}
              label="Profile name"
              maxlength="64"
              required
            />
        <% end %>
        <div class="order-actions">
          <Button.button type="submit" variant="default" color="primary">{@label}</Button.button>
          <Button.button type="button" variant="outline" color="primary" phx-click="close_action">Close</Button.button>
        </div>
      </.form>
    </Card.card>
    """
  end

  attr :topology, :map, required: true
  attr :states, :map, required: true
  attr :questions, :map, required: true

  def floor_map(assigns) do
    assigns = assign(assigns, :legend, @legend)

    ~H"""
    <Card.card variant="theme-panel" aria-labelledby="order-map-heading">
      <div class="order-section-head">
        <h2 id="order-map-heading" class="theme-heading">
          Now · <.floor_link floor={@topology.floor} />
        </h2>
        <ul class="order-map-legend order-meta" aria-label="Work Item states">
          <li :for={state <- @legend}>
            <.state_bead state={state} />
            {if(state == "held", do: "held, paused or pushed back", else: state_label(state))}
          </li>
        </ul>
      </div>
      <.map_group
        :for={group <- Map.get(@topology.groups, nil, [])}
        group={group}
        topology={@topology}
        states={@states}
        questions={@questions}
      />
    </Card.card>
    """
  end

  attr :group, :map, required: true
  attr :topology, :map, required: true
  attr :states, :map, required: true
  attr :questions, :map, required: true

  defp map_group(assigns) do
    stations = Map.get(assigns.topology.stations, assigns.group.id, [])
    {root, peers} = Enum.split_with(stations, &(&1.id == assigns.group.root_station_id))
    groups = Map.get(assigns.topology.groups, assigns.group.id, [])
    assigns = assign(assigns, root: List.first(root), peers: peers, groups: groups)

    ~H"""
    <div class={[
      "order-map-group",
      @root && "order-map-rooted",
      is_nil(@group.parent_group_id) && "order-map-top"
    ]}>
      <.map_station
        :if={@root}
        station={@root}
        states={@states[@root.id]}
        needs_answer={Map.has_key?(@questions, @root.id)}
      />
      <div :if={@peers != [] || @groups != []} class="order-map-well">
        <p class="theme-label">
          {if(@root, do: "Stations the #{@root.name} sends to", else: @group.name)}
        </p>
        <div class="order-map-stations">
          <.map_station
            :for={station <- @peers}
            station={station}
            states={@states[station.id]}
            needs_answer={Map.has_key?(@questions, station.id)}
          />
        </div>
        <section :for={group <- @groups} class="order-map-subgroup" aria-label={group.name}>
          <p class="theme-label">{group.name}</p>
          <.map_group group={group} topology={@topology} states={@states} questions={@questions} />
        </section>
      </div>
    </div>
    """
  end

  attr :station, :map, required: true
  attr :states, :any, required: true
  attr :needs_answer, :boolean, required: true

  defp map_station(assigns) do
    states =
      Enum.reduce(assigns.states || [], %{}, fn {state, count}, acc ->
        Map.update(acc, state, count, &(&1 + count))
      end)

    assigns =
      assign(assigns,
        states: states,
        bead_order: @bead_order,
        highlighted: Map.has_key?(states, "held") || assigns.needs_answer
      )

    ~H"""
    <div class={[
      "order-map-station",
      @highlighted && "order-map-highlight",
      @states == %{} && "order-map-idle"
    ]}>
      <strong>{@station.name}</strong>
      <p :if={@states == %{}}>idle</p>
      <div :if={map_size(Map.delete(@states, "cancelled")) > 0} class="order-map-beads">
        <%= for state <- @bead_order, count = @states[state] do %>
          <span class="sr-only">{count} {state_label(state)}</span>
          <.state_bead :for={_ <- 1..count} state={state} />
        <% end %>
      </div>
      <span :if={@states["cancelled"]} class="order-map-cancelled">{@states["cancelled"]} cancelled</span>
    </div>
    """
  end

  attr :request, :map, required: true

  def approval_request(assigns) do
    ~H"""
    <div id={"approval-request-#{@request.id}"} class="order-question">
      <p class="order-meta"><strong>{@request.station_name}</strong> · {@request.tool_name}</p>
      <p class="order-question-text">{@request.title}</p>
      <p :if={@request.reason} class="order-question-text">{@request.reason}</p>
      <p class="theme-label">Arguments</p>
      <pre class="whitespace-pre-wrap wrap-anywhere"><code>{JSON.encode!(@request.arguments) |> Jason.Formatter.pretty_print()}</code></pre>
      <div class="mt-3 flex flex-wrap gap-2">
        <Button.button
          :for={action <- @request.offered_actions}
          type="button"
          variant="default"
          color="primary"
          phx-click="answer_approval_request"
          phx-value-approval_request_id={@request.id}
          phx-value-action={action}
          phx-disable-with="Sending…"
        >
          {approval_action_label(action)}
        </Button.button>
      </div>
    </div>
    """
  end

  defp approval_action_label("allow_once"), do: "Allow once"
  defp approval_action_label("reject"), do: "Reject"
  defp approval_action_label("allow_for_work_item"), do: "Allow for this Work Item"

  attr :item, :map, required: true

  def item_status(assigns) do
    assigns = assign(assigns, :state, display_state(assigns.item))

    ~H"""
    <div class="order-status" data-work-state={@state}>
      <.state_bead state={@state} />
      <span>
        {work_status_label(@state, @item.approval_waiting)}<span :if={
          @state == "held" && @item.held_detail
        }> · {@item.held_detail}</span><span :if={@item.push_back_count > 0}> · {@item.push_back_count} {if(
          @item.push_back_count == 1,
          do: "push back",
          else: "push backs"
        )}</span>
      </span>
    </div>
    <pre
      :if={@state == "held" && @item[:setup_output] not in [nil, ""]}
      class="order-setup-output"
    >{@item.setup_output}</pre>
    """
  end

  attr :item, :map, required: true
  attr :floor_id, :string, required: true

  def item_title(assigns) do
    ~H"""
    <div class="order-item-title" style={"--item-depth: #{@item.depth}"}>
      <.link
        href={~p"/items/#{@item.id}/transcript"}
        class={[
          "theme-link",
          @item.depth == 0 && "font-bold",
          @item.state == "cancelled" && "work-cancelled"
        ]}
      >
        {@item.title}
      </.link>
      <details class="order-item-details">
        <summary aria-label={"Details for #{@item.title}"}>
          <.icon name="hero-chevron-down" class="size-3.5" />
        </summary>
        <div>
          <p :if={@item.not_responding}>Runner not responding</p>
          <p :if={@item.heard}>
            Runner heard <time datetime={@item.heard["at"]}>{@item.heard["at"]}</time>
          </p>
          <p class="order-meta">
            Profile {@item.profile} · Attempt {@item.attempt} · {usd(@item.spent_nano)} of {usd(
              @item.budget_nano
            )}
          </p>
          <.attachments
            title="Input attachments"
            attachments={@item.attachments}
            floor_id={@floor_id}
          />
          <.attachments
            title="Returned attachments"
            attachments={@item.returned_attachments}
            floor_id={@floor_id}
          />
          <.item_details item={@item} />
        </div>
      </details>
    </div>
    """
  end

  attr :event, :map, required: true

  def history_line(assigns) do
    {verb, state} = history_verb(assigns.event)
    assigns = assign(assigns, verb: verb, state: state, detail: history_detail(assigns.event))

    ~H"""
    <time datetime={DateTime.to_iso8601(@event.at)} title={order_date(@event.at)} class="order-meta">{Calendar.strftime(
      @event.at,
      "%H:%M"
    )}</time>
    <.state_bead state={@state} shape="dot" />
    <p>
      <strong>{@event.actor["name"]}</strong>
      <strong data-work-state={@state} class="order-history-verb">{@verb}</strong>
      <strong>{@event.item_title}</strong><span :if={@event.destination}> → {@event.destination}</span><span
        :if={@detail}
        class="order-meta"
      > · {@detail}</span>
    </p>
    """
  end

  defp history_verb(%{kind: "question_asked"}), do: {"asked a Question about", "held"}
  defp history_verb(%{kind: "question_answered"}), do: {"answered a Question about", "in_work"}
  defp history_verb(%{kind: "question_closed"}), do: {"closed a Question about", "held"}

  defp history_verb(%{kind: "approval_request_raised"}),
    do: {"requested approval for", "held"}

  defp history_verb(%{kind: "approval_request_answered"}),
    do: {"answered an approval request for", "in_work"}

  defp history_verb(%{kind: "approval_request_closed"}),
    do: {"closed an approval request for", "held"}

  defp history_verb(%{kind: "approval_untranslatable"}),
    do: {"reported a permission diagnostic for", "in_work"}

  defp history_verb(%{kind: "rejected"}), do: {"sent back", "held"}
  defp history_verb(%{kind: "pushed_back"}), do: {"pushed back on", "pushed_back"}
  defp history_verb(%{kind: "committed"}), do: {"committed to", "in_work"}

  defp history_verb(%{kind: "wanted_changed", detail: %{"reason" => reason}})
       when reason in ~w(held_gave_up held_crashes held_not_responding held_image_incompatible),
       do: {"held", "held"}

  defp history_verb(%{kind: kind, to_state: state})
       when kind in ~w(submitted created amended accepted returned cancelled resumed paused retried),
       do: {kind, state || "in_work"}

  defp history_verb(%{kind: kind, to_state: state, from_state: from}),
    do: {"recorded #{state_label(kind)} for", state || from || "in_work"}

  defp history_detail(%{kind: kind, detail: detail}) when kind in ~w(created submitted),
    do: if(is_integer(detail["budget_nano"]), do: usd(detail["budget_nano"]))

  defp history_detail(%{kind: "approval_request_raised", detail: detail}),
    do: detail["tool_name"]

  defp history_detail(%{kind: "approval_request_answered", detail: detail}),
    do: approval_history_detail(detail["tool_name"], detail["action"], &approval_action_label/1)

  defp history_detail(%{kind: "approval_request_closed", detail: detail}),
    do: approval_history_detail(detail["tool_name"], detail["close_reason"], &state_label/1)

  defp history_detail(%{kind: "approval_untranslatable", detail: %{"tool_name" => tool_name}}),
    do: "#{tool_name} — the harness offered no answer Matara can give"

  defp history_detail(%{detail: detail}) do
    case Enum.find_value(~w(reason_text held_detail reason reasons text answer), &detail[&1]) do
      value when is_binary(value) ->
        case String.split_at(value, 160) do
          {preview, ""} -> preview
          {preview, _rest} -> preview <> "…"
        end

      _ ->
        nil
    end
  end

  defp approval_history_detail(tool, nil, _label), do: tool
  defp approval_history_detail(nil, value, label), do: label.(value)
  defp approval_history_detail(tool, value, label), do: "#{tool} · #{label.(value)}"

  attr :title, :string, required: true
  attr :attachments, :list, required: true
  attr :floor_id, :string, required: true

  defp attachments(assigns) do
    ~H"""
    <div :if={@attachments != []} class="space-y-1 text-sm">
      <h4 class="font-medium">{@title}</h4>
      <ul class="list-disc space-y-1 ps-5">
        <li :for={attachment <- @attachments} class="wrap-anywhere">
          <% url = attachment["url"] %>
          <% sha256 = attachment["file_sha256"] %>
          <a :if={url} href={url} class="theme-link">{attachment["label"]}</a>
          <a
            :if={sha256}
            href={~p"/floors/#{@floor_id}/files/#{sha256}"}
            class="theme-link"
          >
            {attachment["label"]}
          </a>
        </li>
      </ul>
    </div>
    """
  end

  attr :item, :map, required: true

  defp item_details(assigns) do
    ~H"""
    <Accordion.accordion id={"item-#{@item.id}-details"} multiple>
      <:item
        :if={@item[:request]}
        id={"item-#{@item.id}-request"}
        title="Request"
        trigger_class="order-detail-trigger"
      >
        <p class="whitespace-pre-wrap wrap-anywhere">{@item.request}</p>
      </:item>
      <:item
        :if={@item.acceptance}
        id={"item-#{@item.id}-acceptance"}
        title="Acceptance"
        trigger_class="order-detail-trigger"
      >
        <p class="whitespace-pre-wrap wrap-anywhere">{@item.acceptance}</p>
      </:item>
      <:item
        :if={@item.result}
        id={"item-#{@item.id}-result"}
        title="Result"
        trigger_class="order-detail-trigger"
      >
        <p class="whitespace-pre-wrap wrap-anywhere">{@item.result}</p>
      </:item>
      <:item id={"item-#{@item.id}-wanted"} title="Wanted run" trigger_class="order-detail-trigger">
        <p>Run #{@item.wanted["run"]} · {label(@item.wanted["value"])}</p>
      </:item>
      <:item
        id={"item-#{@item.id}-runtime"}
        title="Runtime report"
        trigger_class="order-detail-trigger"
      >
        <.report report={@item.actual} empty="No runtime report yet" />
      </:item>
      <:item
        id={"item-#{@item.id}-runner"}
        title={session_title(@item.session)}
        trigger_class="order-detail-trigger"
      >
        <.report report={@item.session} empty="No runner report yet" />
      </:item>
    </Accordion.accordion>
    """
  end

  attr :report, :map, required: true
  attr :empty, :string, required: true

  defp report(assigns) do
    ~H"""
    <p :if={is_nil(@report)}>{@empty}</p>
    <div :if={@report} class="space-y-2">
      <p :if={@report["run"]}>Run #{@report["run"]}</p>
      <p :if={@report["reason"]} class="whitespace-pre-wrap wrap-anywhere">{@report["reason"]}</p>
      <p :if={@report["waiting_for"]} class="whitespace-pre-wrap wrap-anywhere">
        Waiting for {@report["waiting_for"]}
      </p>
      <p :if={@report["until"]}>Until {@report["until"]}</p>
    </div>
    """
  end

  defp session_title(nil), do: "Runner report"
  defp session_title(%{"status" => status}), do: "Runner report · #{label(status)}"

  defp label(value) do
    case value |> String.replace("_", " ") |> String.next_grapheme() do
      {first, rest} -> String.upcase(first) <> rest
      nil -> ""
    end
  end
end
