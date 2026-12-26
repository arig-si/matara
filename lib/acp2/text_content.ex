defmodule ACP2.TextContent do
  @moduledoc false
  @enforce_keys [:text]
  defstruct [:text, type: "text"]
end
