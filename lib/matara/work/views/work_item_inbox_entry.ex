defmodule Matara.Work.Views.WorkItemInboxEntry do
  @moduledoc false
  use Ecto.Schema

  alias Matara.Work.Ids

  @primary_key false
  schema "work_item_inbox_entries" do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid, primary_key: true
    field :position, :integer, primary_key: true
    field :text, :string
  end
end
