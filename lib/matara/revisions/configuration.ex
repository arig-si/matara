defmodule Matara.Revisions.Configuration do
  @moduledoc false
  import Ecto.Changeset

  @key ~r/\A[a-z][a-z0-9-]{0,63}\z/
  @max_json_bytes 65_536

  def key_pattern, do: @key

  def key?(value), do: is_binary(value) and Regex.match?(@key, value)

  def http_field_value?(value) do
    is_binary(value) and
      not Regex.match?(~r/\A[ \t]|[ \t]\z|[\x00-\x08\x0A-\x1F\x7F-\xFF]/, value)
  end

  def key_from_name(name) do
    name
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, "-")
    |> String.trim("-")
    |> String.slice(0, 64)
  end

  def validate_key(changeset, field), do: validate_format(changeset, field, @key)

  def validate_keys(changeset, field, max) do
    changeset
    |> validate_required([field])
    |> validate_length(field, max: max)
    |> validate_change(field, fn _, values ->
      cond do
        not Enum.all?(values, &key?/1) -> [{field, "must contain only keys"}]
        Enum.uniq(values) != values -> [{field, "must contain unique keys"}]
        true -> []
      end
    end)
  end

  def validate_object(changeset, field) do
    changeset
    |> validate_required([field])
    |> validate_change(field, fn _, object ->
      if json_value?(object) do
        if IO.iodata_length(JSON.encode_to_iodata!(object)) <= @max_json_bytes,
          do: [],
          else: [{field, "must be at most #{@max_json_bytes} bytes as JSON"}]
      else
        [{field, "must be a JSON object"}]
      end
    end)
  end

  defp json_value?(value) when is_binary(value), do: String.valid?(value)
  defp json_value?(value) when is_struct(value), do: false

  defp json_value?(value) when is_map(value) do
    Enum.all?(value, fn {key, item} ->
      is_binary(key) and String.valid?(key) and json_value?(item)
    end)
  end

  defp json_value?(value) when is_list(value), do: Enum.all?(value, &json_value?/1)
  defp json_value?(value), do: is_number(value) or is_boolean(value) or is_nil(value)
end
