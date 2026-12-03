defmodule Matara.Floors.FloorFile do
  @moduledoc false
  use Matara.Schema

  schema "floor_files" do
    field :floor_id, :binary_id
    field :file_id, :binary_id
    field :sha256, :string
  end
end
