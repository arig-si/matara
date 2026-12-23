defmodule Matara.Floors.FloorFile do
  @moduledoc false
  use Matara.Schema

  alias Matara.Ids

  schema "floor_files" do
    field :floor_id, TypeID, prefix: Ids.floor_prefix(), type: :uuid
    field :file_id, :binary_id
    field :sha256, :string
  end
end
