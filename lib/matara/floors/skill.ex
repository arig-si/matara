defmodule Matara.Floors.Skill do
  @moduledoc false
  use Matara.Schema

  schema "skills" do
    field :revision_id, :binary_id
    field :name, :string
    field :floor_id, :binary_id
    field :file_sha256, :string
  end
end
