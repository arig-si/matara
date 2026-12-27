defmodule ACP2.McpCapabilities do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  @primary_key false
  embedded_schema do
    field :acp, :map
  end

  def changeset(capabilities, attrs), do: cast(capabilities, attrs, [:acp])
end
