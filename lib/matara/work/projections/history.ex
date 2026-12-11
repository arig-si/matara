defmodule Matara.Work.Projections.History do
  @moduledoc false

  import Ecto.Query

  alias Ecto.Multi
  alias Matara.EventStore.Projection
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
  alias Matara.Work.Events.WorkItemProfileChanged
  alias Matara.Work.Events.WorkItemPushedBack
  alias Matara.Work.Events.WorkItemRejected
  alias Matara.Work.Events.WorkItemResumed
  alias Matara.Work.Events.WorkItemReturned
  alias Matara.Work.History
  alias Matara.Work.Partition
  alias Matara.Work.Views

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
    WorkItemProfileChanged => "profile_changed",
    AskAsked => "ask_asked",
    AskAnswered => "ask_answered",
    AskClosed => "ask_closed",
    BlockerRaised => "blocker_raised",
    BlockerCleared => "blocker_cleared"
  }

  @omitted [:work_order_id, :work_item_id, :state]

  def projection do
    %Projection{
      name: "work_order_history",
      partition: Partition.name(),
      decode: &{&1.created_at, Codec.decode(&1)},
      handle: &handle/2,
      after_commit: &after_commit/1
    }
  end

  defp handle(multi, {at, %type{} = event}) when is_map_key(@kinds, type) do
    Multi.run(multi, :history, fn repo, _changes ->
      item = repo.get!(Views.WorkItem, event.work_item_id)

      entry =
        History.write(repo, %{
          work_order_id: item.work_order_id,
          work_item_id: item.id,
          kind: kind(event),
          actor: actor(repo, item, event),
          to_state: Map.get(event, :state),
          detail: detail(event),
          at: at
        })

      {:ok, entry}
    end)
  end

  defp handle(multi, _event), do: multi

  defp after_commit(%{history: entry}), do: History.notify(entry.work_order_id)
  defp after_commit(_changes), do: :ok

  defp kind(%WorkItemCreated{parent_id: nil}), do: "submitted"
  defp kind(%type{}), do: Map.fetch!(@kinds, type)

  defp actor(repo, _item, %WorkItemCreated{parent_id: nil} = event) do
    from(work_order in Views.WorkOrder,
      where: work_order.id == ^event.work_order_id,
      select: work_order.submitted_by_user_id
    )
    |> repo.one()
    |> user_or(nil)
  end

  defp actor(_repo, item, %WorkItemCreated{}), do: {:station, item.customer_station_id}

  defp actor(_repo, item, %type{})
       when type in [WorkItemCommitted, WorkItemPushedBack, WorkItemReturned],
       do: {:station, item.station_id}

  defp actor(_repo, item, %WorkItemAmended{} = event),
    do: user_or(event.amended_by_user_id, item.customer_station_id)

  defp actor(_repo, item, %WorkItemAccepted{} = event),
    do: user_or(event.accepted_by_user_id, item.customer_station_id)

  defp actor(_repo, item, %WorkItemRejected{} = event),
    do: user_or(event.rejected_by_user_id, item.customer_station_id)

  defp actor(_repo, item, %type{} = event)
       when type in [WorkItemBudgetChanged, WorkItemProfileChanged],
       do: user_or(event.changed_by_user_id, item.customer_station_id)

  defp actor(repo, _item, %WorkItemCancelled{} = event) do
    cancelled_with = repo.get!(Views.WorkItem, event.cancelled_with)
    user_or(event.cancelled_by_user_id, cancelled_with.customer_station_id)
  end

  defp actor(_repo, _item, %AskAsked{} = event), do: {:station, event.asking_station_id}

  defp actor(repo, _item, %AskAnswered{} = event) do
    ask = repo.get!(Views.Ask, event.ask_id)
    asked_station_id = if ask.asked_to_kind == :station, do: ask.asked_to_id
    user_or(event.answered_by_user_id, asked_station_id)
  end

  defp actor(_repo, item, %BlockerRaised{}), do: {:station, item.station_id}

  defp actor(_repo, item, %BlockerCleared{cleared_by_user_id: nil} = event) do
    cond do
      is_nil(event.cleared_by) -> :system
      event.cleared_by == item.worker -> {:station, item.station_id}
      true -> {:station, item.customer_station_id}
    end
  end

  defp actor(_repo, _item, %BlockerCleared{} = event), do: {:user, event.cleared_by_user_id}

  defp actor(_repo, _item, _event), do: :system

  defp user_or(nil, nil), do: :system
  defp user_or(nil, station_id), do: {:station, station_id}
  defp user_or(user_id, _station_id), do: {:user, user_id}

  defp detail(%module{} = event) do
    event
    |> Ecto.embedded_dump(:json)
    |> Map.drop(@omitted ++ by_user_fields(module))
    |> Map.reject(fn {_field, value} -> is_nil(value) end)
  end

  defp by_user_fields(module) do
    for field <- module.__schema__(:fields),
        String.ends_with?(Atom.to_string(field), "_by_user_id"),
        do: field
  end
end
