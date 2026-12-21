defmodule Matara.Work.Projections.Asks do
  @moduledoc false

  import Ecto.Query

  alias Ecto.Multi
  alias EventSourcing.Projection
  alias Matara.Work.Codec
  alias Matara.Work.Events.AskAnswered
  alias Matara.Work.Events.AskAsked
  alias Matara.Work.Events.AskClosed
  alias Matara.Work.History
  alias Matara.Work.Partition
  alias Matara.Work.Views.Ask

  def projection do
    %Projection{
      name: "asks",
      partition: Partition.name(),
      decode: &Codec.decode/1,
      project: &project/2,
      after_commit: &after_commit/1
    }
  end

  defp project(multi, %AskAsked{} = event) do
    ask = %Ask{
      id: event.ask_id,
      work_order_id: event.work_order_id,
      work_item_id: event.work_item_id,
      asking_work_item_id: event.asking_work_item_id,
      asking_station_id: event.asking_station_id,
      asked_to_kind: event.asked_to_kind,
      asked_to_id: event.asked_to_id,
      asked_to_work_item_id: event.asked_to_work_item_id,
      text_id: event.text_id,
      wait: event.wait,
      regarding_id: event.regarding_id,
      asked_at: event.asked_at
    }

    multi
    |> Multi.insert(:ask, ask, on_conflict: :nothing, conflict_target: :id)
    |> Multi.put(:work_order_id, event.work_order_id)
  end

  defp project(multi, %AskAnswered{} = event) do
    set(multi, event,
      state: :answered,
      answer_text_id: event.answer_text_id,
      answered_by_user_id: event.answered_by_user_id,
      answered_at: event.answered_at
    )
  end

  defp project(multi, %AskClosed{} = event),
    do: set(multi, event, state: :closed, close_reason: event.reason)

  defp project(multi, _event), do: multi

  defp set(multi, event, changes) do
    multi
    |> Multi.update_all(:ask, from(ask in Ask, where: ask.id == ^event.ask_id), set: changes)
    |> Multi.put(:work_order_id, event.work_order_id)
  end

  defp after_commit(%{work_order_id: id}), do: History.notify(id)
  defp after_commit(_changes), do: :ok
end
