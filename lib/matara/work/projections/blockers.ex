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

  def projection do
    %Projection{
      name: "blockers",
      partition: Partition.name(),
      decode: &Codec.decode/1,
      project: &project/2
    }
  end

  defp project(multi, %BlockerRaised{} = event) do
    Multi.insert(
      multi,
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
  end

  defp project(multi, %BlockerCleared{} = event) do
    Multi.update_all(
      multi,
      {Blocker, event.blocker_id, :cleared},
      from(blocker in Blocker, where: blocker.id == ^event.blocker_id),
      set: [
        cleared_by_user_id: event.cleared_by_user_id,
        cleared_by: event.cleared_by,
        clear_reason_text_id: event.reason_text_id,
        cleared_at: event.cleared_at
      ]
    )
  end

  defp project(multi, _event), do: multi
end
