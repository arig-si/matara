defmodule ACP2.NewSessionResponse do
  @moduledoc false
  use Ecto.Schema

  import ACP2.LenientEmbed
  import Ecto.Changeset

  alias ACP2.ConfigOption

  @primary_key false
  embedded_schema do
    field :session_id, :string
    embeds_many :config_options, ConfigOption
  end

  def changeset(response, attrs) do
    response
    |> cast(attrs, [:session_id])
    |> validate_required([:session_id])
    |> cast_valid_embed(:config_options)
  end
end
