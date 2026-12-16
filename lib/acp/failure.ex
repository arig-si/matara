defmodule ACP.Failure do
  @moduledoc "Classifies Harness errors and parses bounded rate limit delays."

  @limit ~r/\b(?:429|529)\b|rate[ _-]?limit|usage limit|too many requests|overloaded/i
  @reset ~r/(?:resets? (?:after|in)|retry(?: after| in|-after:)|try again in)\s*(\d.*)/i
  @part ~r/^(\d{1,9}(?:\.\d{1,6})?)\s*(milliseconds?|ms|seconds?|secs?|s|minutes?|mins?|m|hours?|hrs?|h|days?|d)?\s*/i

  def classify(code, _) when code in [-32_600, -32_601, -32_602], do: :invalid_request

  def classify(code, message) do
    message =
      if is_binary(message), do: binary_part(message, 0, min(byte_size(message), 4096)), else: ""

    if code in [429, 529] or Regex.match?(@limit, message),
      do: {:limited, reset_seconds(message)},
      else: :transient
  end

  defp reset_seconds(message) do
    with [duration] <- Regex.run(@reset, message, capture: :all_but_first),
         seconds when seconds <= 8 * 86_400 <- duration(duration, 0) do
      ceil(seconds)
    else
      _ -> nil
    end
  end

  defp duration(text, total) do
    case Regex.run(@part, text) do
      [part, number, unit] ->
        {value, ""} = Float.parse(number)

        duration(
          binary_part(text, byte_size(part), byte_size(text) - byte_size(part)),
          total + value * multiplier(String.downcase(unit))
        )

      [_, number] ->
        {value, ""} = Float.parse(number)
        total + value

      nil ->
        total
    end
  end

  defp multiplier("d" <> _), do: 86_400
  defp multiplier("h" <> _), do: 3600
  defp multiplier("ms"), do: 0.001
  defp multiplier("milli" <> _), do: 0.001
  defp multiplier("m" <> _), do: 60
  defp multiplier(_), do: 1
end
