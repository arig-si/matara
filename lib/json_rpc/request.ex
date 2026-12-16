defmodule JSONRPC.Request do
  @moduledoc false
  @enforce_keys [:id, :method]
  defstruct [:id, :method, params: %{}]
end
