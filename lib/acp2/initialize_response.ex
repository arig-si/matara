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
    embeds_one :capabilities, Capabilities, on_replace: :update, defaults_to_struct: true
  end

  def changeset(response, wire) do
    response
    |> Wire.cast(wire, [:protocol_version])
    |> validate_required([:protocol_version])
    |> cast_embed(:info, required: true)
    |> Wire.cast_readable_embed(:capabilities)
  end
end
