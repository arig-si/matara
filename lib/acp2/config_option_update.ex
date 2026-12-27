defmodule ACP2.ConfigOptionUpdate do
  @moduledoc false
  use Ecto.Schema

  import ACP2.LenientEmbed
  import Ecto.Changeset

  alias ACP2.ConfigOption

  @primary_key false
  embedded_schema do
    embeds_many :config_options, ConfigOption
  end

  def changeset(update, %{"config_options" => options} = attrs) when is_list(options) do
    update
    |> cast(attrs, [])
    |> cast_valid_embed(:config_options)
  end

  def changeset(update, _attrs),
    do: update |> change() |> add_error(:config_options, "is invalid")
end
