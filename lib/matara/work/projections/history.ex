defmodule Matara.Work.Projections.History do
  @moduledoc false

  alias Ecto.Multi
  alias EventSourcing.Projection
  alias Matara.Work.Codec
  alias Matara.Work.Events.AskAnswered
  alias Matara.Work.Events.AskAsked
  alias Matara.Work.Events.AskClosed
  alias Matara.Work.Events.BlockerCleared
  alias Matara.Work.Events.BlockerRaised
  alias Matara.Work.Events.WorkItemAccepted
  alias Matara.Work.Events.WorkItemAmended
  alias Matara.Work.Events.WorkItemBudgetChanged
  alias Matara.Work.Events.WorkItemCancelled
  alias Matara.Work.Events.WorkItemCommitted
  alias Matara.Work.Events.WorkItemCreated
  alias Matara.Work.Events.WorkItemPaused
  alias Matara.Work.Events.WorkItemPushedBack
  alias Matara.Work.Events.WorkItemRejected
  alias Matara.Work.Events.WorkItemResumed
  alias Matara.Work.Events.WorkItemReturned
  alias Matara.Work.Events.WorkItemWorkerAssigned
  alias Matara.Work.Events.WorkItemWorkerGone
  alias Matara.Work.Events.WorkItemWorkerStarted
  alias Matara.Work.History
  alias Matara.Work.Partition
  alias Matara.Work.Text

  @kinds %{
    WorkItemCreated => "created",
    WorkItemCommitted => "committed",
    WorkItemPushedBack => "pushed_back",
    WorkItemAmended => "amended",
    WorkItemReturned => "returned",
    WorkItemAccepted => "accepted",
    WorkItemRejected => "rejected",
    WorkItemCancelled => "cancelled",
    WorkItemPaused => "paused",
    WorkItemResumed => "resumed",
    WorkItemBudgetChanged => "budget_changed",
    WorkItemWorkerAssigned => "worker_assigned",
    WorkItemWorkerStarted => "worker_started",
    WorkItemWorkerGone => "worker_gone",
    AskAsked => "ask_asked",
    AskAnswered => "ask_answered",
    AskClosed => "ask_closed",
    BlockerRaised => "blocker_raised",
    BlockerCleared => "blocker_cleared"
  }

  @omitted [:work_order_id, :work_item_id, :state, :worker, :worker_reference]
  @omitted_suffixes ~w(_by_user_id _by_station_id _at)

  def projection do
    %Projection{
      name: "work_order_history",
      partition: Partition.name(),
      decode: &{&1.created_at, Codec.decode(&1)},
      project: &project/2,
      after_commit: &after_commit/1
    }
  end

  defp project(multi, {at, %type{} = event}) when is_map_key(@kinds, type) do
    Multi.run(multi, :history, fn repo, _changes ->
      {text_ids, detail} = Text.split_ids(detail(event))

      entry =
        History.write(repo, %{
          work_order_id: event.work_order_id,
          work_item_id: event.work_item_id,
          kind: kind(event),
          actor: actor(event),
          to_state: Map.get(event, :state),
          detail: detail,
          text_ids: text_ids,
          at: at
        })

      {:ok, entry}
    end)
  end

  defp project(multi, _event), do: multi

  defp after_commit(%{history: entry}), do: History.notify(entry.work_order_id)
  defp after_commit(_changes), do: :ok

  defp kind(%WorkItemCreated{parent_id: nil}), do: "submitted"
  defp kind(%type{}), do: Map.fetch!(@kinds, type)

  defp actor(%WorkItemCreated{parent_id: nil} = event), do: user_or(event.created_by_user_id, nil)

  defp actor(%WorkItemCreated{} = event), do: {:station, event.customer_station_id}
  defp actor(%AskAsked{} = event), do: {:station, event.asking_station_id}

  defp actor(%module{} = event),
    do: user_or(by(event, module, "_by_user_id"), by(event, module, "_by_station_id"))

  defp by(event, module, suffix) do
    Enum.find_value(by_fields(module, suffix), &Map.get(event, &1))
  end

  defp user_or(nil, nil), do: :system
  defp user_or(nil, station_id), do: {:station, station_id}
  defp user_or(user_id, _station_id), do: {:user, user_id}

  defp detail(%module{} = event) do
    event
    |> Ecto.embedded_dump(:json)
    |> Map.drop(@omitted ++ Enum.flat_map(@omitted_suffixes, &by_fields(module, &1)))
    |> Map.reject(fn {_field, value} -> is_nil(value) end)
  end

  defp by_fields(module, suffix) do
    for field <- module.__schema__(:fields),
        String.ends_with?(Atom.to_string(field), suffix),
        do: field
  end
end
