defmodule Matara.Execution.Backoff do
  @moduledoc "How long an LLM Worker waits before it asks again: the delay doubles up to 30 seconds."

  @max to_timeout(second: 30)

  def next(delay), do: min(delay * 2, @max)
end
