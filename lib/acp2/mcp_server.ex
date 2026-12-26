defmodule ACP2.McpServer do
  @moduledoc false
  @enforce_keys [:name, :server_id]
  defstruct [:name, :server_id, type: "acp"]
end
