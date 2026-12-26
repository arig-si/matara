defmodule ACP2.NewSessionResponse do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  alias ACP2.ConfigOption
  alias ACP2.Wire

  @primary_key false
  embedded_schema do
    field :session_id, :string
    embeds_many :config_options, ConfigOption
  end

  def parse(wire) do
    %__MODULE__{}
    |> Wire.cast(wire, [:session_id])
    |> validate_required([:session_id])
    |> put_embed(:config_options, ConfigOption.parse_all(wire["configOptions"]))
    |> apply_action(:parse)
  end
end
