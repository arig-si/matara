defmodule Matara.Revisions.Skill do
  @moduledoc false
  use Matara.Schema

  schema "skills" do
    field :revision_id, :binary_id
    field :name, :string
    field :file_id, :binary_id
  end
end
