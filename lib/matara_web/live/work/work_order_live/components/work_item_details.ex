defmodule MataraWeb.Work.WorkOrderLive.Components.WorkItemDetails do
  @moduledoc false
  use Phoenix.Component

  import MataraWeb.Components.MishkaAlert, only: [mishka_alert: 1]

  import MataraWeb.Components.MishkaTimeline,
    only: [mishka_timeline: 1, mishka_timeline_section: 1]

  import MataraWeb.Components.MishkaTypography,
    only: [mishka_h2: 1, mishka_h3: 1, mishka_p: 1, mishka_small: 1]

  import MataraWeb.WorkComponents, only: [state_badge: 1, usd: 1]

  alias MataraWeb.Components.Atoms.Markdown
  alias MataraWeb.Components.Molecules.ExpandableMarkdown
  alias MataraWeb.Components.Molecules.Fact
  alias MataraWeb.Components.Molecules.LinkList
  alias MataraWeb.Work.WorkOrderLive.Format

  attr :data, :map, required: true

  def work_item_details(assigns) do
    assigns = assign(assigns, :key, "work-item-#{assigns.data.id}")

    ~H"""
    <div id={@key} class="space-y-4 wrap-anywhere">
      <.state_badge state={@data.state} />
      <.mishka_h2 size="text-xl" font_weight="font-bold" class="leading-tight text-balance">
        {@data.title}
      </.mishka_h2>
      <.mishka_p
        :if={@data.station}
        size="text-[13.5px]"
        font_weight="font-semibold"
        class="-mt-2 text-(--muted)"
      >
        {@data.station}
      </.mishka_p>

      <.mishka_alert
        :if={@data.blocker}
        id={"#{@key}-blocker"}
        kind={:warning}
        variant="bordered"
        title={blocker_title(@data.blocker)}
        icon="hero-pause-circle"
      >
        <p class="font-semibold">The agent {@data.blocker.kind}.</p>
        <p :if={@data.blocker.detail} class="text-sm">{@data.blocker.detail}</p>
        <p class="text-sm">
          A member or the Station above it can retry it, which clears the Blocker.
        </p>
      </.mishka_alert>

      <Fact.facts orientation="grid grid-cols-2" divider={false}>
        <Fact.fact size="small" label="Took" value={Format.duration(@data.took_seconds)} />
        <Fact.fact size="small" label="Agent worked" value={Format.duration(@data.worked_seconds)} />
        <Fact.fact
          size="small"
          label="Waited to start"
          value={Format.duration(@data.waited_to_start_seconds)}
        />
        <Fact.fact
          size="small"
          label="Waited for review"
          value={Format.duration(@data.waited_for_review_seconds)}
        />
        <Fact.fact
          size="small"
          label="Spent"
          value={"#{usd(@data.spent_nano)} of #{usd(@data.budget_nano)}"}
          flag={@data.state == "paused" && "Paused, out of budget"}
        />
      </Fact.facts>

      <.section id={"#{@key}-request"} label="Request">
        <ExpandableMarkdown.expandable_markdown
          :if={@data.request}
          id={"#{@key}-request-text"}
          text={@data.request}
          more="Show the full request"
          less="Show less"
        />
        <.mishka_p :if={is_nil(@data.request)} class="text-(--muted)">
          No request was written.
        </.mishka_p>
      </.section>

      <.section id={"#{@key}-result"} label="Result">
        <ExpandableMarkdown.expandable_markdown
          :if={@data.result}
          id={"#{@key}-result-text"}
          text={@data.result}
          more="Show the full result"
          less="Show less"
        />
        <.mishka_p :if={is_nil(@data.result)} class="text-(--muted)">No result yet.</.mishka_p>
      </.section>

      <.section :if={@data.attachments != []} id={"#{@key}-attachments"} label="Attachments">
        <LinkList.link_list links={@data.attachments} />
      </.section>

      <.section
        :if={@data.returned_attachments != []}
        id={"#{@key}-returned"}
        label="Returned attachments"
      >
        <LinkList.link_list links={@data.returned_attachments} />
      </.section>

      <.section :if={@data.happenings != []} id={"#{@key}-happenings"} label="Along the way">
        <.mishka_timeline>
          <.mishka_timeline_section
            :for={{entry, index} <- Enum.with_index(@data.happenings)}
            title={heading(entry)}
            time={stamp(entry.at)}
            bullet_icon={icon(entry.kind)}
            title_class="text-base font-bold mb-1"
          >
            <Markdown.markdown
              :if={entry.text}
              id={"#{@key}-happening-#{index}"}
              text={entry.text}
              class="text-sm"
            />
          </.mishka_timeline_section>
        </.mishka_timeline>
      </.section>

      <.mishka_small>
        <a href={"/items/#{@data.id}/transcript"} class="theme-link inline-block py-2">Transcript</a>
      </.mishka_small>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  slot :inner_block, required: true

  defp section(assigns) do
    ~H"""
    <section class="space-y-1.5 min-w-0" aria-labelledby={"#{@id}-label"}>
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

  defp blocker_title(%{since: nil}), do: "Blocked"
  defp blocker_title(%{since: since}), do: "Blocked since #{stamp(since)}"

  defp heading(%{kind: :asked, by: by, to: to}), do: "#{by || "Someone"} asked #{to || "someone"}"

  defp heading(%{kind: :answered, by: by}), do: "#{by || "Someone"} answered"
  defp heading(%{kind: :closed, by: by}), do: "#{by || "Someone"} closed the Ask unanswered"
  defp heading(%{kind: :send_back, by: by}), do: "#{by || "Someone"} sent it back"

  defp icon(:asked), do: "hero-question-mark-circle"
  defp icon(:answered), do: "hero-chat-bubble-left"
  defp icon(:closed), do: "hero-x-circle"
  defp icon(:send_back), do: "hero-arrow-uturn-left"

  defp stamp(at), do: Calendar.strftime(at, "%b %-d, %H:%M UTC")
end
