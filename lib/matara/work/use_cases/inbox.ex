defmodule Matara.Work.UseCases.Inbox do
  @moduledoc false

  import Ecto.Query

  alias Matara.Accounts
  alias Matara.EventStore
  alias Matara.Input
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Work
  alias Matara.Work.Codec
  alias Matara.Work.InboxWording
  alias Matara.Work.Partition
  alias Matara.Work.Projections
  alias Matara.Work.Queries
  alias Matara.Work.Text
  alias Matara.Work.Views

  @batch 100

  def list_unread_entries(scope, work_item_id) do
    with {:ok, id} <- authorize_inbox(scope, work_item_id) do
      unread = Queries.Inbox.unread_entries(id)

      entries = Repo.all(from entry in unread, order_by: entry.position, limit: @batch)
      pending = Repo.aggregate(unread, :count) - length(entries)
      {:ok, %{entries: word(entries), pending: pending}}
    end
  end

  def mark_entries_read(scope, work_item_id, position) do
    with {:ok, position} <- parse_position(position),
         {:ok, id} <- authorize_inbox(scope, work_item_id) do
      newest =
        Repo.one(
          from entry in Views.WorkItemInboxEntry,
            where: entry.work_item_id == ^id,
            select: coalesce(max(entry.position), 0)
        )

      read_up_to =
        from(inbox in Views.WorkItemInbox,
          where: inbox.id == ^id,
          select: inbox.read_up_to,
          update: [
            set: [
              read_up_to:
                fragment(
                  "GREATEST(?, ?)",
                  inbox.read_up_to,
                  type(^min(position, newest), :integer)
                )
            ]
          ]
        )
        |> Repo.update_all([])
        |> case do
          {1, [read_up_to]} -> read_up_to
          {0, []} -> 0
        end

      {:ok, read_up_to}
    end
  end

  def read_inbox(scope, work_item_id) do
    with {:ok, %{entries: entries, pending: pending}} <- list_unread_entries(scope, work_item_id),
         {:ok, _read_up_to} <- mark_read(scope, work_item_id, List.last(entries)),
         do: {:ok, %{entries: entries, pending: pending, text: InboxWording.batch(entries)}}
  end

  def subscribe_inbox(scope, work_item_id) do
    with {:ok, id} <- authorize_inbox(scope, work_item_id),
         do: Phoenix.PubSub.subscribe(Matara.PubSub, Projections.Inbox.topic(id))
  end

  def unsubscribe_inbox(work_item_id),
    do: Phoenix.PubSub.unsubscribe(Matara.PubSub, Projections.Inbox.topic(work_item_id))

  def subscribe_work_item_ended(work_item_id),
    do: Phoenix.PubSub.subscribe(Matara.PubSub, Projections.Inbox.ended_topic(work_item_id))

  def unsubscribe_work_item_ended(work_item_id),
    do: Phoenix.PubSub.unsubscribe(Matara.PubSub, Projections.Inbox.ended_topic(work_item_id))

  defp word([]), do: []

  defp word(entries) do
    {:ok, recorded} =
      EventStore.read_partition_at(Partition.name(), Enum.map(entries, & &1.position))

    events = Map.new(recorded, &{&1.event_number, Codec.decode(&1)})

    entries =
      for entry <- entries do
        %{
          position: entry.position,
          event: Map.fetch!(events, entry.position),
          actor: Views.WorkItemInboxEntry.actor(entry),
          from_state: entry.from_state
        }
      end

    names = actor_names(Enum.map(entries, & &1.actor))
    texts = texts(Enum.map(entries, & &1.event))

    for entry <- entries,
        do: %{position: entry.position, text: InboxWording.text(entry, names, texts)}
  end

  defp texts(events) do
    ids = Enum.flat_map(events, &Text.ids/1)

    from(text in Text, where: text.id in ^ids, select: {text.id, text.body})
    |> Repo.all()
    |> Map.new()
  end

  defp actor_names(actors) do
    stations = Revisions.station_names(for {:station, id} <- actors, uniq: true, do: id)
    users = Accounts.user_emails(for {:user, id} <- actors, uniq: true, do: id)

    Map.merge(
      Map.new(stations, fn {id, name} -> {{:station, id}, name} end),
      Map.new(users, fn {id, email} -> {{:user, id}, email} end)
    )
  end

  defp mark_read(_scope, _work_item_id, nil), do: {:ok, nil}

  defp mark_read(scope, work_item_id, last),
    do: mark_entries_read(scope, work_item_id, last.position)

  defp parse_position(position) when is_integer(position) and position >= 0, do: {:ok, position}
  defp parse_position(_position), do: Input.invalid_input(:position, "must be a position")

  defp authorize_inbox(scope, work_item_id) do
    with {:ok, item} <- Queries.WorkItems.find_item(work_item_id),
         :ok <- Bodyguard.permit(Work, :read_inbox, scope, item),
         do: {:ok, item.id}
  end
end
