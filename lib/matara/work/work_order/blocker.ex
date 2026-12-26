defmodule Matara.Work.WorkOrder.Blocker do
  @moduledoc false

  use Ecto.Schema

  import Ecto.Changeset

  alias Matara.Ids
  alias Matara.Work.Events.BlockerCleared
  alias Matara.Work.Events.BlockerRaised

  @primary_key false
  embedded_schema do
    field :id, TypeID, prefix: Ids.blocker_prefix()
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :state, Ecto.Enum, values: [:open, :cleared], default: :open
  end

  def apply_event(%__MODULE__{} = blocker, %BlockerRaised{} = event),
    do: update(blocker, id: event.blocker_id, work_item_id: event.work_item_id)

  def apply_event(%__MODULE__{} = blocker, %BlockerCleared{}),
    do: update(blocker, state: :cleared)

  defp update(blocker, changes), do: blocker |> change(changes) |> apply_changes()
end
