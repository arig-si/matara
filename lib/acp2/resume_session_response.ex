defmodule ACP2.ResumeSessionResponse do
  @moduledoc false
  use Ecto.Schema

  alias ACP2.ConfigOption

  @primary_key false
  embedded_schema do
    embeds_many :config_options, ConfigOption
  end

  def parse(wire),
    do: {:ok, %__MODULE__{config_options: ConfigOption.parse_all(wire["configOptions"])}}
end
