defmodule ACP2.ConfigOption do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  alias ACP2.OpenEnum
  alias ACP2.SelectOption
  alias ACP2.Wire

  @primary_key false
  embedded_schema do
    field :config_id, :string
    field :name, :string
    field :type, OpenEnum, values: [:select, :boolean]
    field :current_value, ACP2.JsonValue
    embeds_many :options, SelectOption
  end

  def parse_all(wire) when is_list(wire) do
    for item <- wire, {:ok, option} <- [parse(item)], do: option
  end

  def parse_all(_wire), do: []

  def values(%__MODULE__{type: :boolean}), do: [true, false]
  def values(%__MODULE__{options: options}), do: Enum.map(options, & &1.value)

  defp parse(wire) do
    %__MODULE__{}
    |> Wire.cast(ungroup(wire), [:config_id, :name, :type, :current_value])
    |> validate_required([:config_id, :name, :type, :current_value])
    |> cast_type()
    |> apply_action(:parse)
  end

  defp ungroup(%{"type" => "select", "options" => [%{"groupId" => _} | _] = groups} = wire),
    do: %{
      wire
      | "options" =>
          for(%{"options" => [_ | _] = options} <- groups, option <- options, do: option)
    }

  defp ungroup(wire), do: wire

  defp cast_type(changeset) do
    case {get_field(changeset, :type), get_field(changeset, :current_value)} do
      {:select, value} when is_binary(value) -> cast_embed(changeset, :options, required: true)
      {:boolean, value} when is_boolean(value) -> changeset
      {type, _value} when is_binary(type) -> changeset
      _mismatch -> add_error(changeset, :current_value, "is invalid")
    end
  end
end
