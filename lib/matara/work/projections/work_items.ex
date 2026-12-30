defmodule Matara.Work.Projections.WorkItems do
  @moduledoc false

  import Ecto.Query

  alias Ecto.Multi
  alias EventSourcing.Projection
  alias Matara.Work.Codec
  alias Matara.Work.Events.WorkItemAccepted
  alias Matara.Work.Events.WorkItemAmended
  alias Matara.Work.Events.WorkItemBudgetChanged
  alias Matara.Work.Events.WorkItemCancelled
  alias Matara.Work.Events.WorkItemCommitted
  alias Matara.Work.Events.WorkItemCreated
  alias Matara.Work.Events.WorkItemPaused
  alias Matara.Work.Events.WorkItemPushedBack
  alias Matara.Work.Events.WorkItemRejected
  alias Matara.Work.Events.WorkItemResumed
  alias Matara.Work.Events.WorkItemReturned
  alias Matara.Work.Events.WorkItemSpendReported
  alias Matara.Work.Events.WorkItemWorkerAssigned
  alias Matara.Work.History
  alias Matara.Work.Partition
  alias Matara.Work.Views.WorkItem
  alias Matara.Work.Views.WorkItemAttachment

  @events [
    WorkItemAccepted,
    WorkItemAmended,
    WorkItemBudgetChanged,
    WorkItemCancelled,
    WorkItemCommitted,
    WorkItemCreated,
    WorkItemPaused,
    WorkItemPushedBack,
    WorkItemRejected,
    WorkItemResumed,
    WorkItemReturned,
    WorkItemSpendReported,
    WorkItemWorkerAssigned
  ]

  def projection do
    %Projection{
      name: "work_items",
      partition: Partition.name(),
      decode: &Codec.decode/1,
      project: &changed/2,
      after_commit: &after_commit/1
    }
  end

  def topic, do: "work_item_views"

  defp changed(multi, %type{} = event) when type in @events,
    do:
      multi
      |> project(event)
      |> Multi.put(:work_order_id, event.work_order_id)
      |> Multi.put(:work_item_id, to_string(event.work_item_id))

  defp changed(multi, _event), do: multi

  defp after_commit(%{work_order_id: work_order_id, work_item_id: id}) do
    Phoenix.PubSub.broadcast(Matara.PubSub, topic(), {:work_item_view, id})
    History.notify(work_order_id)
  end

  defp after_commit(_changes), do: :ok

  defp project(multi, %WorkItemCreated{} = event) do
    multi
    |> Multi.insert(
      {WorkItem, event.work_item_id, :created},
      %WorkItem{
        id: event.work_item_id,
        work_order_id: event.work_order_id,
        parent_id: event.parent_id,
        station_id: event.station_id,
        customer_station_id: event.customer_station_id,
        title: event.title,
        request_text_id: event.request_text_id,
        acceptance_text_id: event.acceptance_text_id,
        budget_nano: event.budget_nano,
        state: to_string(event.state),
        created_at: event.created_at,
        state_changed_at: event.created_at
      },
      on_conflict: :nothing,
      conflict_target: :id
    )
    |> insert_attachments(event, event.attachments, "input", 1)
  end

  defp project(multi, %WorkItemCommitted{} = event),
    do:
      set(multi, event, :committed, event.committed_at,
        state: to_string(event.state),
        commitment_text_id: event.understanding_text_id
      )

  defp project(multi, %WorkItemPushedBack{} = event),
    do:
      set(multi, event, :pushed_back, event.pushed_back_at,
        state: to_string(event.state),
        push_back_count: event.round
      )

  defp project(multi, %WorkItemAmended{} = event) do
    edits =
      event
      |> Map.take([:title, :request_text_id, :acceptance_text_id])
      |> Enum.reject(fn {_field, value} -> is_nil(value) end)

    reset = if event.rounds_reset, do: [push_back_count: 0, commitment_text_id: nil], else: []
    changes = [state: to_string(event.state)] ++ edits ++ reset
    set(multi, event, :amended, event.amended_at, changes)
  end

  defp project(multi, %WorkItemReturned{} = event) do
    multi
    |> set(event, :returned, event.returned_at,
      state: to_string(event.state),
      result_text_id: event.result_text_id,
      returned_attempt: event.attempt
    )
    |> insert_attachments(event, event.attachments ++ event.bundles, "returned", event.attempt)
  end

  defp project(multi, %WorkItemAccepted{} = event),
    do:
      set(multi, event, :accepted, event.accepted_at,
        state: to_string(event.state),
        ended_at: event.accepted_at
      )

  defp project(multi, %WorkItemRejected{} = event),
    do:
      set(multi, event, :rejected, event.rejected_at,
        state: to_string(event.state),
        attempt: event.attempt + 1
      )

  defp project(multi, %WorkItemCancelled{} = event),
    do:
      set(multi, event, :cancelled, event.cancelled_at,
        state: to_string(event.state),
        ended_at: event.cancelled_at
      )

  defp project(multi, %WorkItemSpendReported{} = event) do
    multi
    |> Multi.update_all(
      {WorkItem, event.work_item_id, :spend_reported},
      from(item in WorkItem, where: item.id == ^event.work_item_id),
      inc: [own_spend_nano: event.amount_nano]
    )
    |> Multi.update_all(
      {WorkItem, event.work_item_id, :spent},
      from(item in WorkItem,
        join:
          line in fragment(
            """
            (WITH RECURSIVE line(id, parent_id) AS (
              SELECT id, parent_id FROM work_item_views WHERE id = ?
              UNION ALL
              SELECT parent.id, parent.parent_id FROM work_item_views parent
              JOIN line ON parent.id = line.parent_id
            )
            SELECT id FROM line)
            """,
            type(^event.work_item_id, item.id)
          ),
        on: line.id == item.id
      ),
      inc: [spent_nano: event.amount_nano]
    )
  end

  defp project(multi, %WorkItemBudgetChanged{} = event),
    do: set(multi, event, :budget_changed, nil, budget_nano: event.new_nano)

  defp project(multi, %WorkItemPaused{} = event),
    do: set(multi, event, :paused, event.paused_at, state: to_string(event.state))

  defp project(multi, %WorkItemResumed{} = event),
    do: set(multi, event, :resumed, event.resumed_at, state: to_string(event.state))

  defp project(multi, %WorkItemWorkerAssigned{} = event),
    do: set(multi, event, :worker_assigned, nil, worker: event.worker)

  defp insert_attachments(multi, _event, [], _kind, _attempt), do: multi

  defp insert_attachments(multi, event, attachments, kind, attempt) do
    rows =
      Enum.with_index(attachments, fn attachment, position ->
        %{
          work_item_id: event.work_item_id,
          kind: kind,
          attempt: attempt,
          position: position,
          work_order_id: event.work_order_id,
          label: attachment.label,
          url: attachment.url,
          file_sha256: attachment.file_sha256
        }
      end)

    Multi.insert_all(
      multi,
      :attachments,
      WorkItemAttachment,
      rows,
      on_conflict: :nothing,
      conflict_target: [:work_item_id, :kind, :attempt, :position]
    )
  end

  defp set(multi, event, step, at, changes) do
    changes =
      if Keyword.has_key?(changes, :state),
        do: changes ++ [state_changed_at: at],
        else: changes

    Multi.update_all(
      multi,
      {WorkItem, event.work_item_id, step},
      from(item in WorkItem, where: item.id == ^event.work_item_id),
      set: changes
    )
  end
end
