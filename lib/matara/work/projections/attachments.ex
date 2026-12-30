defmodule Matara.Work.Projections.Attachments do
  @moduledoc false

  alias Ecto.Multi
  alias EventSourcing.Projection
  alias Matara.Work.Codec
  alias Matara.Work.Events.WorkItemCreated
  alias Matara.Work.Events.WorkItemReturned
  alias Matara.Work.Partition
  alias Matara.Work.Views.WorkItemAttachment

  def projection do
    %Projection{
      name: "work_item_attachments",
      partition: Partition.name(),
      decode: &Codec.decode/1,
      project: &project/2
    }
  end

  defp project(multi, %WorkItemCreated{} = event),
    do: insert(multi, event, event.attachments, "input", 1, nil)

  defp project(multi, %WorkItemReturned{} = event),
    do:
      insert(
        multi,
        event,
        event.attachments ++ event.bundles,
        "returned",
        event.attempt,
        length(event.attachments)
      )

  defp project(multi, _event), do: multi

  defp insert(multi, _event, [], _kind, _attempt, _first_bundle), do: multi

  defp insert(multi, event, attachments, kind, attempt, first_bundle) do
    rows =
      attachments
      |> Enum.with_index()
      |> Enum.map(fn {attachment, position} ->
        %{
          work_item_id: event.work_item_id,
          kind: kind,
          attempt: attempt,
          position: position,
          bundle: not is_nil(first_bundle) and position >= first_bundle,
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
