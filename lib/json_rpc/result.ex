defmodule JSONRPC.Result do
  @moduledoc false
  @enforce_keys [:id, :result]
  defstruct [:id, :result]
end
