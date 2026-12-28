defmodule Matara.Work.Projections.Blockers do
  @moduledoc false

  import Ecto.Query

  alias Ecto.Multi
  alias EventSourcing.Projection
  alias Matara.Work.Codec
  alias Matara.Work.Events.BlockerCleared
  alias Matara.Work.Events.BlockerRaised
  alias Matara.Work.Partition
  alias Matara.Work.Views.Blocker
  alias Matara.Work.WorkItemChanges

  def projection do
    %Projection{
      name: "blockers",
      partition: Partition.name(),
      decode: &Codec.decode/1,
      project: &project/2,
      after_commit: &after_commit/1
    }
  end

  def topic, do: "work_item_blockers"

  defp project(multi, %BlockerRaised{} = event) do
    multi
    |> Multi.insert(
      {Blocker, event.blocker_id, :raised},
      %Blocker{
        id: event.blocker_id,
        work_order_id: event.work_order_id,
        work_item_id: event.work_item_id,
        reason: event.reason,
        detail: event.detail,
        raised_by: event.raised_by,
        raised_at: event.raised_at
      },
      on_conflict: :nothing,
      conflict_target: :id
    )
    |> Multi.put(:work_item_id, to_string(event.work_item_id))
  end

  defp project(multi, %BlockerCleared{} = event) do
    multi
    |> Multi.update_all(
      {Blocker, event.blocker_id, :cleared},
      from(blocker in Blocker, where: blocker.id == ^event.blocker_id),
      set: [
        cleared_by_user_id: event.cleared_by_user_id,
        cleared_by: event.cleared_by,
        clear_reason_text_id: event.reason_text_id,
        cleared_at: event.cleared_at
      ]
    )
    |> Multi.put(:work_item_id, to_string(event.work_item_id))
  end

  defp project(multi, _event), do: multi

  defp after_commit(%{work_item_id: id}) do
    Phoenix.PubSub.broadcast(Matara.PubSub, topic(), {:work_item_blockers, id})
    WorkItemChanges.publish(id)
  end

  defp after_commit(_changes), do: :ok
end
