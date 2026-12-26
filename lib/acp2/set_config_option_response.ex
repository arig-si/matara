defmodule ACP2.SetConfigOptionResponse do
  @moduledoc false
  use Ecto.Schema

  alias ACP2.ConfigOption

  @primary_key false
  embedded_schema do
    embeds_many :config_options, ConfigOption
  end

  def parse(%{"configOptions" => options}) when is_list(options),
    do: {:ok, %__MODULE__{config_options: ConfigOption.parse_all(options)}}

  def parse(_wire), do: {:error, :malformed}
end
