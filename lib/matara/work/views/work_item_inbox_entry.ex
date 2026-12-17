defmodule Matara.Work.Views.WorkItemInboxEntry do
  @moduledoc false
  use Ecto.Schema

  alias Matara.Work.Ids
  alias Matara.Work.WorkItemState

  @kinds [
    :amended,
    :ask_answered,
    :ask_asked,
    :blocker_raised,
    :budget_changed,
    :cancelled,
    :committed,
    :pushed_back,
    :rejected,
    :returned
  ]

  @primary_key false
  schema "work_item_inbox_entries" do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid, primary_key: true
    field :position, :integer, primary_key: true
    field :kind, Ecto.Enum, values: @kinds
    field :actor_kind, Ecto.Enum, values: [:you, :station, :user]
    field :actor_id, Ecto.UUID
    field :from_state, Ecto.Enum, values: WorkItemState.values()
    field :detail, :map
    field :texts, :map, virtual: true
  end

  def actor_fields(nil), do: %{}
  def actor_fields(:you), do: %{actor_kind: :you}
  def actor_fields({kind, id}), do: %{actor_kind: kind, actor_id: id}

  def actor(%{actor_kind: nil}), do: nil
  def actor(%{actor_kind: :you}), do: :you
  def actor(%{actor_kind: kind, actor_id: id}), do: {kind, id}
end
