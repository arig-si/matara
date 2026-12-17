defmodule Matara.Work.Queries.Inbox do
  @moduledoc false

  import Ecto.Query

  alias Matara.Repo
  alias Matara.Work.Views.WorkItemInbox
  alias Matara.Work.Views.WorkItemInboxEntry

  def unread_entry_count(work_item_id),
    do: work_item_id |> unread_entries() |> Repo.aggregate(:count)

  def unread_entries(work_item_id) do
    from entry in WorkItemInboxEntry,
      join: inbox in WorkItemInbox,
      on: inbox.id == entry.work_item_id,
      where: entry.work_item_id == ^work_item_id and entry.position > inbox.read_up_to
  end
end
