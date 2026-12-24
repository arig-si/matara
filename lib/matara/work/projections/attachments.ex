defmodule Matara.Work.Projections.Attachments do
  @moduledoc false

  alias Ecto.Multi
  alias EventSourcing.Projection
  alias Matara.Work.Codec
  alias Matara.Work.Events.WorkItemCreated
  alias Matara.Work.Events.WorkItemReturned
  alias Matara.Work.History
  alias Matara.Work.Partition
  alias Matara.Work.Views.WorkItemAttachment

  def projection do
    %Projection{
      name: "work_item_attachments",
      partition: Partition.name(),
      decode: &Codec.decode/1,
      project: &changed/2,
      after_commit: &after_commit/1
    }
  end

  defp changed(multi, %type{} = event) when type in [WorkItemCreated, WorkItemReturned],
    do: multi |> project(event) |> Multi.put(:work_order_id, event.work_order_id)

  defp changed(multi, _event), do: multi

  defp after_commit(%{work_order_id: id}), do: History.notify(id)
  defp after_commit(_changes), do: :ok

  defp project(multi, %WorkItemCreated{} = event),
    do: insert(multi, event, event.attachments, "input", 1)

  defp project(multi, %WorkItemReturned{} = event),
    do: insert(multi, event, event.attachments ++ event.bundles, "returned", event.attempt)

  defp insert(multi, _event, [], _kind, _attempt), do: multi

  defp insert(multi, event, attachments, kind, attempt) do
    rows =
      attachments
      |> Enum.with_index()
      |> Enum.map(fn {attachment, position} ->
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
      {WorkItemAttachment, event.work_item_id, kind, attempt},
      WorkItemAttachment,
      rows,
      on_conflict: :nothing,
      conflict_target: [:work_item_id, :kind, :attempt, :position]
    )
  end
end
