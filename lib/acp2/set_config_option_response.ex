defmodule ACP2.SetConfigOptionResponse do
  @moduledoc false
  use Ecto.Schema

  import ACP2.LenientEmbed
  import Ecto.Changeset

  alias ACP2.ConfigOption

  @primary_key false
  embedded_schema do
    embeds_many :config_options, ConfigOption
  end

  def changeset(response, %{"config_options" => options} = attrs) when is_list(options) do
    response
    |> cast(attrs, [])
    |> cast_valid_embed(:config_options)
  end

  def changeset(response, _attrs),
    do: response |> change() |> add_error(:config_options, "is invalid")
end
