defmodule ACP2.PermissionRequest do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  alias ACP2.PermissionOption
  alias ACP2.Wire

  @primary_key false
  embedded_schema do
    field :id, ACP2.JsonValue
    field :session_id, :string
    field :title, :string
    embeds_many :options, PermissionOption
  end

  def parse(id, wire) do
    %__MODULE__{id: id}
    |> Wire.cast(wire, [:session_id, :title])
    |> validate_required([:session_id, :title])
    |> cast_embed(:options, required: true)
    |> apply_action(:parse)
  end
end
