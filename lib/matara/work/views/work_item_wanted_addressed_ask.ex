defmodule Matara.Work.Views.WorkItemWantedAddressedAsk do
  @moduledoc false
  use Ecto.Schema

  alias Matara.Work.Ids

  @primary_key {:id, TypeID, prefix: Ids.ask_prefix(), type: :uuid}
  schema "work_item_wanted_addressed_asks" do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :position, :integer
  end
end
