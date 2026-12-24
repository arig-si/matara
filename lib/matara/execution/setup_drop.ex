defmodule Matara.Execution.SetupDrop do
  @moduledoc "How many times in a row an Extension dropped while it prepared a Workbench of one Work Item."
  use Ecto.Schema

  alias Matara.Ids

  @primary_key {:work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid,
                autogenerate: false}
  schema "execution_setup_drops" do
    field :count, :integer
  end
end
