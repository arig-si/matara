defmodule Matara.Work.Queries.Inbox do
  @moduledoc """
  Queries of the inbox of a Work Item, from the views. An entry is unread when
  its position is after the one the Work Item's runner has read up to.
  """

  import Ecto.Query

  alias Matara.Work.Views.{WorkItemInbox, WorkItemInboxEntry}

  def unread_entries(work_item_id) do
    from entry in WorkItemInboxEntry,
      join: inbox in WorkItemInbox,
      on: inbox.id == entry.work_item_id,
      where: entry.work_item_id == ^work_item_id and entry.position > inbox.read_up_to
  end
end
