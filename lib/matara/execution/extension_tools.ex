defmodule Matara.Execution.ExtensionTools do
  @moduledoc "The tools of their own that Extensions bring to the agent of a Work Item."

  import Matara.Execution.ExtensionFailure, only: [failed: 2]

  alias Matara.Execution.Workbenches
  alias Matara.Extensions

  require Logger

  @list_timeout_ms to_timeout(second: 10)
  @timeout_ms to_timeout(minute: 2)
  @name ~r/\A[a-zA-Z0-9_-]{1,64}\z/

  def list do
    Extensions.tool_extensions()
    |> Task.async_stream(&tools/1, timeout: :infinity)
    |> Enum.flat_map(fn {:ok, tools} -> tools end)
  end

  defp tools(%{identifier: identifier, short_name: short_name}) do
    case Extensions.request(identifier, "tool/list", %{}, @list_timeout_ms) do
      {:ok, %{"tools" => tools}} when is_list(tools) ->
        for %{"name" => name, "description" => description, "inputSchema" => %{} = schema} <-
              tools,
            is_binary(name) and name =~ @name do
          %{
            identifier: identifier,
            name: name,
            offered_as: "#{short_name}__#{name}",
            description: description,
            input_schema: schema
          }
        end

      other ->
        {:error, {:failed, message}} = failed(other, identifier)
        Logger.warning("Could not list the tools of Extension #{identifier}: #{message}")
        []
    end
  end

  def call(work_item_id, %{identifier: identifier, name: name}, arguments) do
    with {:ok, workbench} <- Workbenches.fetch_for_work_item(work_item_id) do
      params = %{workbenchId: to_string(workbench.id), name: name, arguments: arguments}

      case Extensions.request(identifier, "tool/call", params, @timeout_ms) do
        {:ok, %{"result" => result}} -> {:ok, result}
        other -> failed(other, identifier)
      end
    end
  end
end
