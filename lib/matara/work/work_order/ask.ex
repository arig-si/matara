defmodule Matara.Work.WorkOrder.Ask do
  @moduledoc """
  An Ask inside the `Matara.Work.WorkOrder` aggregate: a question about a Work
  Item from its supplier to its customer, or from its customer's runner to its
  supplier.
  """

  alias Matara.Work.Events.{AskAnswered, AskAsked, AskClosed}

  defstruct [
    :id,
    :work_item_id,
    :asking_work_item_id,
    :asking_station_id,
    :asked_to_kind,
    :asked_to_id,
    :asked_to_work_item_id,
    :text,
    :regarding_id,
    :answer,
    :answered_by_user_id,
    :close_reason,
    wait: false,
    state: :open
  ]

  def apply_event(%__MODULE__{} = ask, %AskAsked{} = event) do
    %{
      ask
      | id: event.ask_id,
        work_item_id: event.work_item_id,
        asking_work_item_id: event.asking_work_item_id,
        asking_station_id: event.asking_station_id,
        asked_to_kind: event.asked_to_kind,
        asked_to_id: event.asked_to_id,
        asked_to_work_item_id: event.asked_to_work_item_id,
        text: event.text,
        wait: event.wait,
        regarding_id: event.regarding_id
    }
  end

  def apply_event(%__MODULE__{} = ask, %AskAnswered{} = event),
    do: %{
      ask
      | state: :answered,
        answer: event.answer,
        answered_by_user_id: event.answered_by_user_id
    }

  def apply_event(%__MODULE__{} = ask, %AskClosed{} = event),
    do: %{ask | state: :closed, close_reason: event.reason}

  def addressed_to_work_item?(ask, item) do
    ask.asked_to_kind == :station and ask.asked_to_id == item.station_id and
      ask.asked_to_work_item_id == item.id
  end

  def check(%{state: :open}, :answer), do: :ok

  def check(ask, :answer),
    do: {:error, {:rule, "Ask #{ask.id} is #{ask.state}. You can only answer an open Ask."}}
end
