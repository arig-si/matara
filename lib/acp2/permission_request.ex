defmodule ACP2.PermissionRequest do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  alias ACP2.PermissionOption

  @primary_key false
  embedded_schema do
    field :id, ACP2.JsonValue
    field :session_id, :string
    field :title, :string
    embeds_many :options, PermissionOption
  end

  def changeset(request, attrs) do
    request
    |> cast(attrs, [:session_id, :title])
    |> validate_required([:session_id, :title])
    |> cast_embed(:options, required: true)
  end
end
