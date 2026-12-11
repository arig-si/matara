defmodule Matara.Work.UseCases.Inbox do
  @moduledoc false

  import Ecto.Query

  alias Matara.Input
  alias Matara.Repo
  alias Matara.Work
  alias Matara.Work.InboxWording
  alias Matara.Work.Projections
  alias Matara.Work.Queries
  alias Matara.Work.Views

  @batch 100

  def list_unread_entries(scope, work_item_id) do
    with {:ok, id} <- authorize_inbox(scope, work_item_id) do
      unread = Queries.Inbox.unread_entries(id)

      entries =
        Repo.all(
          from entry in unread,
            order_by: entry.position,
            limit: @batch,
            select: %{position: entry.position, text: entry.text}
        )

      pending = Repo.aggregate(unread, :count) - length(entries)
      {:ok, %{entries: entries, pending: pending}}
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

  def unread_entry_count(work_item_id),
    do: work_item_id |> Queries.Inbox.unread_entries() |> Repo.aggregate(:count)

  def subscribe_work_item_ended(work_item_id),
    do: Phoenix.PubSub.subscribe(Matara.PubSub, Projections.Inbox.ended_topic(work_item_id))

  def unsubscribe_work_item_ended(work_item_id),
    do: Phoenix.PubSub.unsubscribe(Matara.PubSub, Projections.Inbox.ended_topic(work_item_id))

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
