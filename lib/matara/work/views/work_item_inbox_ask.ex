defmodule Matara.Work.Views.WorkItemInboxAsk do
  @moduledoc false
  use Matara.Schema, :view

  @primary_key {:id, TypeID, prefix: Ids.ask_prefix(), type: :uuid}
  schema "work_item_inbox_asks" do
    field :asking_work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :asked_station_id, Ecto.UUID
  end
end
