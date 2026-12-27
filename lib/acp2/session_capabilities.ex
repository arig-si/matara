defmodule ACP2.SessionCapabilities do
  @moduledoc false
  use Ecto.Schema

  import ACP2.LenientEmbed
  import Ecto.Changeset

  alias ACP2.McpCapabilities
  alias ACP2.SupportMarker

  @primary_key false
  embedded_schema do
    field :system_prompt, SupportMarker
    embeds_one :mcp, McpCapabilities
  end

  def changeset(capabilities, attrs) do
    capabilities
    |> cast(attrs, [:system_prompt])
    |> cast_valid_embed(:mcp)
  end
end
