defmodule Matara.Revisions.Skill do
  @moduledoc false
  use Matara.Schema

  alias Matara.Ids

  schema "skills" do
    field :revision_id, TypeID, prefix: Ids.revision_prefix(), type: :uuid
    field :name, :string
    field :file_id, :binary_id
  end
end
