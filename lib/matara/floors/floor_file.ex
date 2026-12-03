defmodule Matara.Floors.FloorFile do
  @moduledoc false
  use Matara.Schema

  # One per digest on a Floor. `sha256` is copied from the File.
  schema "floor_files" do
    field :floor_id, :binary_id
    field :file_id, :binary_id
    field :sha256, :string
  end
end
