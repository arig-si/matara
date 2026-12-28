defmodule Matara.Work.UseCases.Inbox do
  @moduledoc false

  import Ecto.Query

  alias Matara.Accounts
  alias Matara.Input
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Work
  alias Matara.Work.Queries
  alias Matara.Work.Views

  @batch 100

  def list_unread_entries(scope, work_item_id) do
    with {:ok, id} <- authorize_inbox(scope, work_item_id) do
      unread = Queries.Inbox.unread_entries(id)

      entries = Repo.all(from entry in unread, order_by: entry.position, limit: @batch)
      pending = Repo.aggregate(unread, :count) - length(entries)
      entries = preload(entries)

      {:ok, %{entries: entries, actor_names: actor_names(entries), pending: pending}}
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
    with {:ok, %{entries: entries} = unread} <- list_unread_entries(scope, work_item_id),
         {:ok, _read_up_to} <- mark_read(scope, work_item_id, List.last(entries)),
         do: {:ok, unread}
  end

  defp preload(entries) do
    for entry <- Repo.preload(entries, Views.WorkItemInboxEntry.__schema__(:associations)),
        do: %{entry | actor: Views.WorkItemInboxEntry.actor(entry)}
  end

  defp actor_names(entries) do
    actors = Enum.map(entries, & &1.actor)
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
    with {:ok, item} <- Repo.fetch(Views.WorkItem, work_item_id),
         :ok <- Bodyguard.permit(Work, :read_inbox, scope, item),
         do: {:ok, item.id}
  end
end
