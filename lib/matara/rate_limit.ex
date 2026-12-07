defmodule Matara.RateLimit do
  @moduledoc """
  Rate limiter for Matara, backed by `:ets`.

  Check and increment a limit with `hit/3`, for example allowing 10 requests per second:

      Matara.RateLimit.hit("some-key", :timer.seconds(1), 10)

  See `Hammer` for the full API and the Hammer tutorial for usage patterns.
  """

  use Hammer, backend: :ets, algorithm: :fix_window_per_key
end
