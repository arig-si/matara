defmodule Matara.Floors.FloorFile do
  @moduledoc false
  use Matara.Schema

  alias Matara.Ids
  alias Matara.TypedId

  schema "floor_files" do
    field :floor_id, TypedId, prefix: Ids.floor_prefix()
    field :file_id, :binary_id
    field :sha256, :string
  end
end
