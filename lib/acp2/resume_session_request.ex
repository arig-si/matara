defmodule ACP2.ResumeSessionRequest do
  @moduledoc false
  @enforce_keys [:session_id, :cwd]
  defstruct [:session_id, :cwd, :system_prompt, mcp_servers: []]
end
