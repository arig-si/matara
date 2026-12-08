defmodule Matara.Work.Evented.InboxProjection do
  @moduledoc """
  The background projection of the `work` partition that keeps the inbox of
  every Work Item, as `Matara.Work.Evented.Inbox` decides it. An entry is known
  by its position, the `event_number` of its event in the partition, so a Work
  Item's entries are ordered by it and a reader marks them read up to one.

  After a batch commits, it tells the subscribers of a Work Item's topic
  `{:work_item_inbox, work_item_id, {:entry, %{position: position, text: text}}}`
  for a new entry and `{:work_item_inbox, work_item_id, {:state, state}}` when
  the Work Item's state changes. When the Work Item is accepted or cancelled it
  also tells the subscribers of its ended topic `{:work_item_ended,
  work_item_id}`.
  """

  import Ecto.Query

  alias Ecto.Multi
  alias Matara.{Accounts, Revisions}
  alias Matara.EventStore.Projection
  alias Matara.Work.Evented.{Codec, Inbox, InboxWording, Partition, Text}
  alias Matara.Work.Views.{WorkItemInbox, WorkItemInboxAsk, WorkItemInboxEntry}

  def projection do
    %Projection{
      name: "work_item_inbox",
      partition: Partition.name(),
      decode: &{&1.event_number, Codec.decode(&1)},
      handle: &handle/2,
      after_commit: &after_commit/1
    }
  end

  @final_states [:accepted, :cancelled]

  def topic(work_item_id), do: "work_item_inbox:#{work_item_id}"
  def ended_topic(work_item_id), do: "work_item_ended:#{work_item_id}"

  defp handle(multi, {position, event}) do
    Multi.run(multi, :inbox, fn repo, _changes ->
      changes = Inbox.receive_event(event, &lookup(repo, &1))
      entries = for {:entry, _id, entry} <- changes, do: entry
      words = {names(repo, Enum.map(entries, & &1.actor)), texts(repo, entries)}
      {:ok, Enum.flat_map(changes, &write(repo, position, words, &1))}
    end)
  end

  defp after_commit(%{inbox: told}) do
    Enum.each(told, fn {id, message} ->
      Phoenix.PubSub.broadcast(Matara.PubSub, topic(id), {:work_item_inbox, id, message})

      with {:state, state} when state in @final_states <- message,
           do: Phoenix.PubSub.broadcast(Matara.PubSub, ended_topic(id), {:work_item_ended, id})
    end)
  end

  defp lookup(repo, {:work_item, id}), do: repo.get(WorkItemInbox, id)
  defp lookup(repo, {:ask, id}), do: repo.get(WorkItemInboxAsk, id)

  defp write(repo, _position, _words, {:open, inbox}) do
    repo.insert!(struct(WorkItemInbox, inbox), on_conflict: :nothing, conflict_target: :id)
    [{to_string(inbox.id), {:state, inbox.state}}]
  end

  defp write(repo, _position, _words, {:ask, ask}) do
    repo.insert!(struct(WorkItemInboxAsk, ask), on_conflict: :nothing, conflict_target: :id)
    []
  end

  defp write(repo, _position, _words, {:state, id, state}) do
    repo.update_all(from(inbox in WorkItemInbox, where: inbox.id == ^id), set: [state: state])
    [{to_string(id), {:state, state}}]
  end

  defp write(repo, position, {names, texts}, {:entry, id, entry}) do
    text = InboxWording.text(entry, names, texts)
    repo.insert!(%WorkItemInboxEntry{work_item_id: id, position: position, text: text})
    [{to_string(id), {:entry, %{position: position, text: text}}}]
  end

  defp texts(repo, entries) do
    ids = Enum.flat_map(entries, &Text.ids(&1.event))

    repo.all(from text in Text, where: text.id in ^ids, select: {text.id, text.body})
    |> Map.new()
  end

  defp names(repo, actors) do
    station_ids = for {:station, id} <- actors, do: id
    user_ids = for {:user, id} <- actors, do: id

    stations =
      repo.all(
        from station in Revisions.stations(),
          where: station.id in ^station_ids,
          select: {{:station, station.id}, station.name}
      )

    users = for id <- Enum.uniq(user_ids), do: {{:user, id}, Accounts.get_user_email!(id)}
    Map.new(stations ++ users)
  end
end
