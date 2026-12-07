defmodule Matara.Work.Evented.HistoryProjection do
  @moduledoc """
  The background projection of the `work` partition that writes the History of
  every Work Order with `Matara.Work.Evented.History.write/2`: one entry for
  each event of a Work Order's stream, or of a Work Item's runner stream, that a
  person should see. An entry happened when its event was recorded.

  The entry's `detail` is the event's fields, without the ids the entry already
  has, its state and the person who acted, and with the body of each text the
  event refers to under the text's name, such as `understanding` for
  `understanding_text_id`.

  An event names the person who acted, when one did. Otherwise the actor is the
  Station that acts on the Work Item: its supplier when it commits, pushes back
  or returns it, its customer when it amends, accepts, rejects, cancels or
  changes it. The root Work Item's creation is the entry `submitted`, by the
  person who submitted the Work Order, as the Work Order's row has it. Holds and
  paused or resumed budgets are the system's.
  """

  import Ecto.Query

  alias Ecto.Multi
  alias Matara.EventStore.Projection
  alias Matara.Work.Evented.{Codec, History, Partition, Text}

  alias Matara.Work.Events.{
    AskAnswered,
    AskAsked,
    AskClosed,
    RunnerHeld,
    RunnerRetried,
    WorkItemAccepted,
    WorkItemAmended,
    WorkItemBudgetChanged,
    WorkItemCancelled,
    WorkItemCommitted,
    WorkItemCreated,
    WorkItemPaused,
    WorkItemProfileChanged,
    WorkItemPushedBack,
    WorkItemRejected,
    WorkItemResumed,
    WorkItemReturned
  }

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
    RunnerHeld => "held",
    RunnerRetried => "retried"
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
          detail: detail(repo, event),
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
    repo.one(
      from work_order in Views.WorkOrder,
        where: work_order.id == ^event.work_order_id,
        select: work_order.submitted_by_user_id
    )
    |> person_or(nil)
  end

  defp actor(_repo, item, %WorkItemCreated{}), do: {:station, item.customer_station_id}

  defp actor(_repo, item, %type{})
       when type in [WorkItemCommitted, WorkItemPushedBack, WorkItemReturned],
       do: {:station, item.station_id}

  defp actor(_repo, item, %WorkItemAmended{} = event),
    do: person_or(event.amended_by_user_id, item.customer_station_id)

  defp actor(_repo, item, %WorkItemAccepted{} = event),
    do: person_or(event.accepted_by_user_id, item.customer_station_id)

  defp actor(_repo, item, %WorkItemRejected{} = event),
    do: person_or(event.rejected_by_user_id, item.customer_station_id)

  defp actor(_repo, item, %type{} = event)
       when type in [WorkItemBudgetChanged, WorkItemProfileChanged],
       do: person_or(event.changed_by_user_id, item.customer_station_id)

  defp actor(repo, _item, %WorkItemCancelled{} = event) do
    cancelled_with = repo.get!(Views.WorkItem, event.cancelled_with)
    person_or(event.cancelled_by_user_id, cancelled_with.customer_station_id)
  end

  defp actor(_repo, _item, %AskAsked{} = event), do: {:station, event.asking_station_id}

  defp actor(repo, _item, %AskAnswered{} = event) do
    ask = repo.get!(Views.Ask, event.ask_id)
    asked_station_id = if ask.asked_to_kind == :station, do: ask.asked_to_id
    person_or(event.answered_by_user_id, asked_station_id)
  end

  defp actor(_repo, _item, %RunnerRetried{} = event),
    do: person_or(event.retried_by_user_id, nil)

  defp actor(_repo, _item, _event), do: :system

  defp person_or(nil, nil), do: :system
  defp person_or(nil, station_id), do: {:station, station_id}
  defp person_or(user_id, _station_id), do: {:user, user_id}

  defp detail(repo, %module{} = event) do
    bodies =
      repo.all(
        from text in Text, where: text.id in ^Text.ids(event), select: {text.id, text.body}
      )
      |> Map.new()

    event
    |> Ecto.embedded_dump(:json)
    |> Map.drop(@omitted ++ by_user_fields(module))
    |> Enum.flat_map(fn
      {_field, nil} -> []
      {field, value} -> [detail_field(Atom.to_string(field), value, bodies)]
    end)
    |> Map.new()
  end

  defp detail_field("text_id", id, bodies), do: {"text", Map.fetch!(bodies, id)}

  defp detail_field(field, value, bodies) do
    case String.split(field, "_text_id") do
      [name, ""] -> {name, Map.fetch!(bodies, value)}
      _ -> {field, value}
    end
  end

  defp by_user_fields(module) do
    for field <- module.__schema__(:fields),
        String.ends_with?(Atom.to_string(field), "_by_user_id"),
        do: field
  end
end
