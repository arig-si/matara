defmodule Matara.Execution.McpServer do
  @moduledoc "The MCP server an agent is given, answered in process: the tools of the Work Item as the Worker."

  @callback handle_request(scope :: struct(), request :: map()) ::
              {:ok, result :: map()} | {:error, code :: integer(), message :: String.t()}
end
