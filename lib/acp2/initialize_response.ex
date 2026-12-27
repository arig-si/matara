defmodule ACP2.InitializeResponse do
  @moduledoc false
  use Ecto.Schema

  import ACP2.LenientEmbed
  import Ecto.Changeset

  alias ACP2.Capabilities
  alias ACP2.Implementation

  @primary_key false
  embedded_schema do
    field :protocol_version, :integer
    embeds_one :info, Implementation
    embeds_one :capabilities, Capabilities, on_replace: :update, defaults_to_struct: true
  end

  def changeset(response, attrs) do
    response
    |> cast(attrs, [:protocol_version])
    |> validate_required([:protocol_version])
    |> cast_embed(:info, required: true)
    |> cast_valid_embed(:capabilities)
  end
end
