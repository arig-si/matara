defmodule Matara.Floors.Secret do
  @moduledoc false
  use Matara.OpenApi

  alias Matara.Configuration
  alias Matara.Ids
  alias Matara.Input
  alias Matara.TypedId

  @max_value_bytes 8192

  @primary_key false
  schema "floor_secrets" do
    field :floor_id, TypedId, prefix: Ids.floor_prefix(), primary_key: true
    field :name, :string, primary_key: true
    field :ciphertext, :binary, redact: true
    field :last_set_at, :utc_datetime_usec
  end

  open_api_property(key: :name, schema: key())
  open_api_property(key: :last_set_at, schema: timestamp())

  open_api_schema(
    title: "FloorSecret",
    description: "A secret stored on a Floor. Its value is never shown.",
    properties: [:name, :last_set_at],
    required: [:name, :last_set_at]
  )

  def referenced_names(headers),
    do: headers |> Enum.flat_map(&header_reference/1) |> Enum.uniq() |> Enum.sort()

  def fill_headers(headers, values) do
    headers
    |> Enum.map(fn {header, value} ->
      {String.downcase(header, :ascii), header_value(value, values)}
    end)
    |> Enum.sort()
  end

  def validate_name(name) do
    if Configuration.key?(name), do: :ok, else: Input.invalid_input(:name, "is invalid")
  end

  def validate_value(value) do
    if Configuration.http_field_value?(value) and byte_size(value) in 1..@max_value_bytes do
      :ok
    else
      Input.invalid_input(
        :value,
        "must be a nonempty ASCII HTTP header value of at most #{@max_value_bytes} bytes"
      )
    end
  end

  defp header_reference({_header, %{"secret" => name}}), do: [name]
  defp header_reference({_header, value}) when is_binary(value), do: []

  defp header_value(%{"secret" => name}, values), do: Map.fetch!(values, name)
  defp header_value(value, _values) when is_binary(value), do: value
end
