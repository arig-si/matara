defmodule ACP2.McpCapabilities do
  @moduledoc false
  use Ecto.Schema

  alias ACP2.Wire

  @primary_key false
  embedded_schema do
    field :acp, ACP2.SupportMarker
  end

  def changeset(capabilities, wire), do: Wire.cast(capabilities, wire, [:acp])
end
