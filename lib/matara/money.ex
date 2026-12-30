defmodule Matara.Money do
  @moduledoc "Parse dollars and cents exactly and display nanodollars as currency."

  @max_nano 9_007_199_254_740_991
  @nano_per_cent 10_000_000

  def max_nano, do: @max_nano

  def parse(value, field, mode \\ :positive) do
    case decimal(value) do
      :too_precise ->
        precision_error(field)

      {:ok, %Decimal{exp: exponent}} when exponent < -2 ->
        precision_error(field)

      {:ok, %Decimal{sign: sign, coef: coef}}
      when mode == :positive and is_integer(coef) and (sign == -1 or coef == 0) ->
        {:error, "#{field} must be more than $0"}

      {:ok, %Decimal{sign: sign, coef: coef, exp: exponent}} when is_integer(coef) ->
        to_nano(sign * coef, exponent + 9, field)

      _ ->
        {:error, "#{field} must be a valid dollar amount"}
    end
  end

  def format(nano) when is_integer(nano) and nano > 0 and nano < @nano_per_cent, do: "<$0.01"

  def format(nano) when is_integer(nano) do
    dollars = Decimal.round(Decimal.new(1, abs(nano), -9), 2)
    sign = if nano < 0 and dollars.coef != 0, do: "-", else: ""
    "#{sign}$#{Decimal.to_string(dollars, :normal)}"
  end

  defp decimal(value) when is_binary(value) do
    value = value |> String.trim() |> without_dollar_sign()

    cond do
      Regex.match?(~r/\A[+-]?[0-9]*\.[0-9]{3,}(?:[eE][+-]?[0-9]+)?\z/, value) ->
        :too_precise

      Regex.match?(~r/[eE]/, value) and
          not Regex.match?(~r/[eE][+-]?0*(?:[0-3]?[0-9]|40)\z/, value) ->
        :error

      true ->
        Decimal.cast(value)
    end
  end

  defp decimal(value), do: Decimal.cast(value)

  defp without_dollar_sign("$" <> value), do: value
  defp without_dollar_sign("+$" <> value), do: value
  defp without_dollar_sign("-$" <> value), do: "-" <> value
  defp without_dollar_sign(value), do: value

  defp to_nano(coef, shift, field) when shift <= 18,
    do: check_range(coef * Integer.pow(10, shift), field)

  defp to_nano(_coef, _shift, field), do: overflow(field)

  defp check_range(nano, _field) when abs(nano) <= @max_nano, do: {:ok, nano}
  defp check_range(_nano, field), do: overflow(field)

  defp precision_error(field),
    do: {:error, "#{field} must be in dollars and cents, with at most two decimal places"}

  defp overflow(field), do: {:error, "#{field} is too large"}
end
