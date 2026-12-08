defmodule MataraWeb.Work.WorkOrderLive.Components.WorkItemDetails do
  @moduledoc false
  use Phoenix.Component

  import MataraWeb.WorkComponents, only: [state_badge: 1, usd: 1]

  alias MataraWeb.Work.WorkOrderLive.Components.WorkItemDetailsElements, as: Details
  alias MataraWeb.Components.Molecules.ExpandableMarkdown
  alias MataraWeb.Work.WorkOrderLive.Format
  alias MataraWeb.Components.Atoms.Markdown
  alias MataraWeb.Work.WorkOrderLive.Components.OutcomeElements, as: Element
  alias MataraWeb.Components.Molecules.Fact

  attr :data, :map, required: true

  def work_item_details(assigns) do
    assigns = assign(assigns, :key, "work-item-#{assigns.data.id}")

    ~H"""
    <div id={@key} class="wop-work-item-details">
      <.state_badge state={@data.state} class="wop-details-state" />
      <Details.title>{@data.title}</Details.title>
      <Details.station :if={@data.station}>{@data.station}</Details.station>

      <Details.hold :if={@data.hold}>
        <Details.hold_heading since={@data.hold.since} />
        <p class="wop-hold-line">The agent {@data.hold.kind}.</p>
        <p :if={@data.hold.detail} class="wop-hold-detail">{@data.hold.detail}</p>
        <p class="wop-hold-retry">The Station above it, or an Owner, can retry it.</p>
      </Details.hold>

      <Fact.facts>
        <Fact.fact label="Took">{Format.duration(@data.took_seconds)}</Fact.fact>
        <Fact.fact label="Agent worked">{Format.duration(@data.worked_seconds)}</Fact.fact>
        <Fact.fact label="Waited to start">
          {Format.duration(@data.waited_to_start_seconds)}
        </Fact.fact>
        <Fact.fact label="Waited for review">
          {Format.duration(@data.waited_for_review_seconds)}
        </Fact.fact>
        <Fact.fact label="Spent" flag={@data.state == "paused" && "Paused, out of budget"}>
          {usd(@data.spent_nano)}<span class="wop-summary-budget"> of {usd(@data.budget_nano)}</span>
        </Fact.fact>
      </Fact.facts>

      <Details.section id={"#{@key}-request"} label="Request">
        <ExpandableMarkdown.expandable_markdown
          :if={@data.request}
          id={"#{@key}-request-text"}
          text={@data.request}
          more="Show the full request"
          less="Show less"
        />
        <Element.note :if={is_nil(@data.request)}>No request was written.</Element.note>
      </Details.section>

      <Details.section id={"#{@key}-result"} label="Result">
        <ExpandableMarkdown.expandable_markdown
          :if={@data.result}
          id={"#{@key}-result-text"}
          text={@data.result}
          more="Show the full result"
          less="Show less"
        />
        <Element.note :if={is_nil(@data.result)}>No result yet.</Element.note>
      </Details.section>

      <Details.section :if={@data.attachments != []} id={"#{@key}-attachments"} label="Attachments">
        <Element.link_list links={@data.attachments} />
      </Details.section>

      <Details.section
        :if={@data.returned_attachments != []}
        id={"#{@key}-returned"}
        label="Returned attachments"
      >
        <Element.link_list links={@data.returned_attachments} />
      </Details.section>

      <Details.section :if={@data.happenings != []} id={"#{@key}-happenings"} label="Along the way">
        <Details.happenings>
          <Details.happening
            :for={{entry, index} <- Enum.with_index(@data.happenings)}
            kind={entry.kind}
            at={entry.at}
            heading={heading(entry)}
          >
            <Markdown.markdown
              :if={entry.text}
              id={"#{@key}-happening-#{index}"}
              text={entry.text}
              class="wop-happening-text"
            />
          </Details.happening>
        </Details.happenings>
      </Details.section>

      <Details.transcript_link href={"/items/#{@data.id}/transcript"} />
    </div>
    """
  end

  defp heading(%{kind: :asked, by: by, to: to}),
    do: "#{by || "Someone"} asked #{to || "someone"}"

  defp heading(%{kind: :answered, by: by}), do: "#{by || "Someone"} answered"
  defp heading(%{kind: :closed, by: by}), do: "#{by || "Someone"} closed the Ask unanswered"
  defp heading(%{kind: :send_back, by: by}), do: "#{by || "Someone"} sent it back"
end
