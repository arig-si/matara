defmodule ACP2.SessionCapabilities do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  alias ACP2.McpCapabilities

  @primary_key false
  embedded_schema do
    field :system_prompt, :map
    embeds_one :mcp, McpCapabilities
  end

  def changeset(capabilities, attrs) do
    capabilities
    |> cast(attrs, [:system_prompt])
    |> cast_embed(:mcp)
  end
end
