defmodule Matara.Execution.ExtensionTools do
  @moduledoc "The tools of their own that Extensions bring to the agent of a Work Item."

  alias Matara.Execution.Workbenches
  alias Matara.Extensions

  def list do
    Extensions.tool_extensions()
    |> Task.async_stream(&Extensions.list_tools/1, timeout: :infinity)
    |> Enum.flat_map(fn {:ok, tools} -> tools end)
  end

  def call(work_item_id, tool, arguments) do
    with {:ok, workbench} <- Workbenches.fetch_for_work_item(work_item_id) do
      Extensions.call_tool(to_string(workbench.id), tool, arguments)
    end
  end
end
