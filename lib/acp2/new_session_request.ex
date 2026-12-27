defmodule ACP2.NewSessionRequest do
  @moduledoc false
  @enforce_keys [:cwd]
  defstruct [:cwd, :system_prompt, mcp_servers: []]
end
