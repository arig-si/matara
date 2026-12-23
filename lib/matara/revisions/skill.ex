defmodule Matara.Revisions.Skill do
  @moduledoc false
  use Matara.Schema

  alias Matara.Ids
  alias Matara.TypedId

  schema "skills" do
    field :revision_id, TypedId, prefix: Ids.revision_prefix()
    field :name, :string
    field :file_id, :binary_id
  end
end
