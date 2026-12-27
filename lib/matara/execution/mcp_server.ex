defmodule Matara.Execution.McpServer do
  @moduledoc "The MCP server a Harness is given, answered in process as the principal of its session."

  @callback handle_request(scope :: struct(), request :: map()) ::
              {:ok, result :: map()} | {:error, code :: integer(), message :: String.t()}
end
