defmodule JSONRPC.Notification do
  @moduledoc false
  @enforce_keys [:method]
  defstruct [:method, params: %{}]
end
