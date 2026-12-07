defmodule Matara.Work.WorkOrder.Ask do
  @moduledoc """
  An Ask inside the `Matara.Work.WorkOrder` aggregate: a question about a Work
  Item from its supplier to its customer, or from its customer's runner to its
  supplier.
  """

  use Ecto.Schema

  import Ecto.Changeset

  alias Matara.Work.Events.{AskAnswered, AskAsked, AskClosed}
  alias Matara.Work.Ids

  @primary_key false
  embedded_schema do
    field :id, TypeID, prefix: Ids.ask_prefix()
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :asking_work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :asking_station_id, Ecto.UUID
    field :asked_to_kind, Ecto.Enum, values: [:user, :station]
    field :asked_to_id, Ecto.UUID
    field :asked_to_work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :text, :string
    field :wait, :boolean, default: false
    field :regarding_id, TypeID, prefix: Ids.ask_prefix()
    field :state, Ecto.Enum, values: [:open, :answered, :closed], default: :open
    field :answer, :string
    field :answered_by_user_id, Ecto.UUID
    field :close_reason, Ecto.Enum, values: [:accepted, :cancelled]
  end

  def apply_event(%__MODULE__{} = ask, %AskAsked{} = event) do
    update(ask,
      id: event.ask_id,
      work_item_id: event.work_item_id,
      asking_work_item_id: event.asking_work_item_id,
      asking_station_id: event.asking_station_id,
      asked_to_kind: event.asked_to_kind,
      asked_to_id: event.asked_to_id,
      asked_to_work_item_id: event.asked_to_work_item_id,
      text: event.text,
      wait: event.wait,
      regarding_id: event.regarding_id
    )
  end

  def apply_event(%__MODULE__{} = ask, %AskAnswered{} = event) do
    update(ask,
      state: :answered,
      answer: event.answer,
      answered_by_user_id: event.answered_by_user_id
    )
  end

  def apply_event(%__MODULE__{} = ask, %AskClosed{} = event),
    do: update(ask, state: :closed, close_reason: event.reason)

  def addressed_to_work_item?(ask, item) do
    ask.asked_to_kind == :station and ask.asked_to_id == item.station_id and
      ask.asked_to_work_item_id == item.id
  end

  def check(%{state: :open}, :answer), do: :ok

  def check(ask, :answer),
    do: {:error, {:rule, "Ask #{ask.id} is #{ask.state}. You can only answer an open Ask."}}

  defp update(ask, changes), do: ask |> change(changes) |> apply_changes()
end
