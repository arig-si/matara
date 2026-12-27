defmodule ACP2.ResumeSessionResponse do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  alias ACP2.ConfigOption

  @primary_key false
  embedded_schema do
    embeds_many :config_options, ConfigOption
  end

  def changeset(response, attrs) do
    response
    |> cast(attrs, [])
    |> cast_embed(:config_options)
  end
end
