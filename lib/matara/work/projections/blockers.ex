defmodule Matara.Work.Projections.Blockers do
  @moduledoc false

  import Ecto.Query

  alias Ecto.Multi
  alias EventSourcing.Projection
  alias Matara.Work.Codec
  alias Matara.Work.Events.BlockerCleared
  alias Matara.Work.Events.BlockerRaised
  alias Matara.Work.History
  alias Matara.Work.Partition
  alias Matara.Work.Views.Blocker

  def projection do
    %Projection{
      name: "blockers",
      partition: Partition.name(),
      decode: &Codec.decode/1,
      project: &changed/2,
      after_commit: &after_commit/1
    }
  end

  defp changed(multi, %type{} = event) when type in [BlockerRaised, BlockerCleared],
    do: multi |> project(event) |> Multi.put(:work_order_id, event.work_order_id)

  defp changed(multi, _event), do: multi

  defp after_commit(%{work_order_id: id}), do: History.notify(id)
  defp after_commit(_changes), do: :ok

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
end
