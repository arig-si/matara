defmodule MataraWeb.CustomerMcp.Numbers do
  @moduledoc false

  # Match the built-in JSON decoder's integer size limit when expanding an ID.
  @max_integer_digits 310

  def request_id(id) when is_integer(id) or is_binary(id), do: {:ok, id}

  def request_id({:json_decimal, token}) do
    case parts(token) do
      {_, "", _} ->
        {:ok, 0}

      {sign, digits, power}
      when power >= 0 and byte_size(digits) + power <= @max_integer_digits ->
        {:ok, sign * String.to_integer(digits) * Integer.pow(10, power)}

      _ ->
        :error
    end
  end

  def request_id(_id), do: :error

  def integer?({:json_decimal, token}) do
    {_, digits, power} = parts(token)
    digits == "" or power >= 0
  end

  def integer?(value), do: is_integer(value)

  def priority?({:json_decimal, token}) do
    case parts(token) do
      {_, "", _} -> true
      {1, "1", 0} -> true
      {1, digits, power} -> byte_size(digits) + power <= 0
      _ -> false
    end
  end

  def priority?(value), do: value in [0, 1]

  # JSON decoding has already checked the token grammar. Track the coefficient
  # and power of ten separately, so comparisons never expand large exponents.
  defp parts("-" <> token), do: parts(token, -1)
  defp parts(token), do: parts(token, 1)

  defp parts(token, sign) do
    [coefficient | exponent] = :binary.split(token, ["e", "E"])
    [whole | fraction] = :binary.split(coefficient, ".")
    fraction = List.first(fraction, "")
    coefficient = String.trim_leading(whole <> fraction, "0")
    digits = String.trim_trailing(coefficient, "0")
    power = exponent(List.first(exponent, "0")) - byte_size(fraction)
    {sign, digits, power + byte_size(coefficient) - byte_size(digits)}
  end

  defp exponent("-" <> digits), do: -magnitude(digits)
  defp exponent("+" <> digits), do: magnitude(digits)
  defp exponent(digits), do: magnitude(digits)

  defp magnitude(digits) do
    case String.trim_leading(digits, "0") do
      "" -> 0
      digits when byte_size(digits) <= 7 -> String.to_integer(digits)
      # Neither the full 1 MiB body nor the integer expansion cap can offset this.
      _ -> 10_000_000
    end
  end
end
