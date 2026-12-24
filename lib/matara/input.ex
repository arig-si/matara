defmodule Matara.Input do
  @moduledoc false
  import Ecto.Changeset

  alias Matara.Ids
  alias Matara.Text

  @max_bigint 9_223_372_036_854_775_807

  def parse_uuid(id) when is_binary(id) and byte_size(id) == 36, do: Ecto.UUID.cast(id)
  def parse_uuid(_id), do: :error

  def parse_counter(value, range) when is_integer(value) do
    if value in range, do: {:ok, value}, else: :error
  end

  def parse_counter(text, range) when is_binary(text) and byte_size(text) <= 20 do
    case Integer.parse(text) do
      {value, ""} -> parse_counter(value, range)
      _ -> :error
    end
  end

  def parse_counter(_value, _range), do: :error

  def max_bigint, do: @max_bigint

  def traverse_errors(changeset),
    do: Ecto.Changeset.traverse_errors(changeset, &interpolate_error/1)

  def interpolate_error({message, opts}) do
    Regex.replace(~r/%{(\w+)}/, message, fn _, key ->
      opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
    end)
  end

  def invalid_input(field, message), do: refuse({%{}, %{}}, field, message)

  def refuse(data, field, message, opts \\ []),
    do: data |> change() |> add_error(field, message, opts) |> apply_action(:validate)

  def parse_input(attrs, fields, optional \\ [])

  def parse_input(attrs, fields, optional) when is_map(attrs) do
    types =
      Map.new(fields, fn
        {field, :id} ->
          {field, Ecto.UUID}

        {field, :floor_id} ->
          {field, :any}

        {field, rule}
        when rule in [:string, :nonblank_string, :nonempty_string, :iso_date] or is_list(rule) ->
          {field, :string}

        {field, {rule, _limit}} when rule in [:string, :nonblank_string, :nonempty_string] ->
          {field, :string}

        {field, _rule} ->
          {field, :integer}
      end)

    changeset =
      {%{}, types}
      |> cast(Map.take(attrs, Enum.map(Map.keys(types), &Atom.to_string/1)), Map.keys(types),
        empty_values: [],
        force_changes: true
      )
      |> validate_required(Map.keys(types) -- optional)

    fields
    |> Enum.reduce(changeset, fn {field, rule}, changeset ->
      validate_change(changeset, field, fn _, value ->
        validate_value(field, rule, attrs[Atom.to_string(field)], value)
      end)
    end)
    |> apply_action(:validate)
  end

  def parse_input(_attrs, _fields, _optional), do: invalid_input(:request, "must be an object")

  defp validate_value(field, {rule, limit}, _raw, text)
       when rule in [:string, :nonblank_string, :nonempty_string],
       do: Text.errors(field, text, rule, limit)

  defp validate_value(field, rule, _raw, text)
       when rule in [:string, :nonblank_string, :nonempty_string],
       do: Text.errors(field, text, rule, nil)

  defp validate_value(field, allowed, _raw, value) when is_list(allowed) do
    if value in allowed, do: [], else: [{field, "is invalid"}]
  end

  defp validate_value(field, :id, raw, _value) do
    case parse_uuid(raw) do
      {:ok, _id} -> []
      :error -> [{field, "must be a UUID"}]
    end
  end

  defp validate_value(field, :floor_id, raw, _value) do
    case Ids.parse_floor_id(raw) do
      {:ok, _id} -> []
      :error -> [{field, "is invalid"}]
    end
  end

  defp validate_value(field, :iso_date, raw, _value) do
    with {:ok, %Date{year: year} = date} when year in 1..9999 <- Date.from_iso8601(raw),
         true <- raw == Date.to_iso8601(date) do
      []
    else
      _ -> [{field, "must be a date in YYYY-MM-DD format"}]
    end
  end

  defp validate_value(field, rule, number, number) when is_integer(number) do
    validate_integer(field, rule, number)
  end

  defp validate_value(field, _rule, _raw, _value), do: [{field, "must be a whole number"}]

  defp validate_integer(field, :positive, number), do: range(field, number, 1..@max_bigint)
  defp validate_integer(field, :integer, number), do: range(field, number, 0..@max_bigint)
  defp validate_integer(field, %Range{} = range, number), do: range(field, number, range)

  defp validate_integer(_field, {:at_least, minimum}, number) when number >= minimum, do: []

  defp validate_integer(field, {:at_least, minimum}, _number),
    do: [{field, {"must be at least %{min}", [min: minimum]}}]

  defp range(field, number, first..last//_ = range) do
    if number in range,
      do: [],
      else: [{field, {"must be between %{min} and %{max}", [min: first, max: last]}}]
  end
end
