defmodule ACP2.SessionCapabilities do
  @moduledoc false
  use Ecto.Schema

  alias ACP2.McpCapabilities
  alias ACP2.SupportMarker
  alias ACP2.Wire

  @primary_key false
  embedded_schema do
    field :system_prompt, SupportMarker
    embeds_one :mcp, McpCapabilities
  end

  def changeset(capabilities, wire) do
    capabilities
    |> Wire.cast(wire, [:system_prompt])
    |> Wire.cast_readable_embed(:mcp)
  end
end
