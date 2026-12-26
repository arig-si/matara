defmodule ACP2.InitializeResponse do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  alias ACP2.Capabilities
  alias ACP2.Implementation
  alias ACP2.Wire

  @primary_key false
  embedded_schema do
    field :protocol_version, :integer
    embeds_one :info, Implementation
    embeds_one :capabilities, Capabilities
  end

  def parse(wire) do
    %__MODULE__{}
    |> Wire.cast(wire, [:protocol_version])
    |> validate_required([:protocol_version])
    |> cast_embed(:info, required: true)
    |> put_embed(:capabilities, Capabilities.parse(wire["capabilities"]))
    |> apply_action(:parse)
  end
end
