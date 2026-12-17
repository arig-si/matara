defmodule Matara.Work.Projections.Inbox do
  @moduledoc false

  import Ecto.Query

  alias Ecto.Multi
  alias EventSourcing.Projection
  alias Matara.Work.Codec
  alias Matara.Work.Events.AskAnswered
  alias Matara.Work.Events.AskAsked
  alias Matara.Work.Partition
  alias Matara.Work.Projections.InboxUpdates
  alias Matara.Work.Views.WorkItemInbox
  alias Matara.Work.Views.WorkItemInboxAsk
  alias Matara.Work.Views.WorkItemInboxEntry
  alias Matara.Work.WorkItemState

  def projection do
    %Projection{
      name: "work_item_inbox",
      partition: Partition.name(),
      decode: &{&1.event_number, Codec.decode(&1)},
      project: &project/2,
      after_commit: &after_commit/1
    }
  end

  @ended_states WorkItemState.ended()

  def topic(work_item_id), do: "work_item_inbox:#{work_item_id}"
  def ended_topic(work_item_id), do: "work_item_ended:#{work_item_id}"

  defp project(multi, {position, event}) do
    Multi.run(multi, :inbox, fn repo, _changes ->
      updates = InboxUpdates.updates_for(event, fetch(repo, event))
      {:ok, Enum.flat_map(updates, &apply_update(repo, position, &1))}
    end)
  end

  defp after_commit(%{inbox: touched}) do
    for id <- touched |> Enum.map(&elem(&1, 0)) |> Enum.uniq(),
        do: Phoenix.PubSub.broadcast(Matara.PubSub, topic(id), {:work_item_inbox, id})

    for {id, state} <- touched,
        state in @ended_states,
        do: Phoenix.PubSub.broadcast(Matara.PubSub, ended_topic(id), {:work_item_ended, id})
  end

  defp fetch(_repo, %AskAsked{asked_to_work_item_id: nil}), do: %{}

  defp fetch(repo, %AskAsked{asked_to_work_item_id: id}), do: %{item: repo.get(WorkItemInbox, id)}

  defp fetch(repo, %AskAnswered{ask_id: id}) do
    query =
      from ask in WorkItemInboxAsk,
        left_join: item in WorkItemInbox,
        on: item.id == ask.asking_work_item_id,
        where: ask.id == ^id,
        select: %{ask: ask, item: item}

    repo.one(query) || %{}
  end

  defp fetch(repo, %{work_item_id: id}) do
    query =
      from item in WorkItemInbox,
        left_join: parent in WorkItemInbox,
        on: parent.id == item.parent_id,
        where: item.id == ^id,
        select: %{item: item, parent: parent}

    repo.one(query) || %{}
  end

  defp fetch(_repo, _event), do: %{}

  defp apply_update(repo, _position, {:open_inbox, inbox}) do
    repo.insert!(struct(WorkItemInbox, inbox),
      on_conflict: {:replace, [:state]},
      conflict_target: :id
    )

    [{to_string(inbox.id), inbox.state}]
  end

  defp apply_update(repo, _position, {:record_ask, ask}) do
    repo.insert!(struct(WorkItemInboxAsk, ask), on_conflict: :nothing, conflict_target: :id)
    []
  end

  defp apply_update(repo, _position, {:set_state, id, state}) do
    repo.update_all(from(inbox in WorkItemInbox, where: inbox.id == ^id), set: [state: state])
    [{to_string(id), state}]
  end

  defp apply_update(repo, position, {:add_entry, id, entry}) do
    {actor, fields} = Map.pop!(entry, :actor)
    fields = Map.merge(fields, WorkItemInboxEntry.actor_fields(actor))

    repo.insert!(
      struct!(WorkItemInboxEntry, Map.merge(fields, %{work_item_id: id, position: position}))
    )

    [{to_string(id), nil}]
  end
end
