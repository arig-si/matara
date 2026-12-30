defmodule Matara.Extensions.Client.Tools do
  @moduledoc false

  alias Matara.Extensions.Client

  require Logger

  @list_timeout_ms to_timeout(second: 10)
  @timeout_ms to_timeout(minute: 2)
  @name ~r/\A[a-zA-Z0-9_-]{1,64}\z/

  def list_tools(%{identifier: identifier, handle: handle}) do
    case Client.request(identifier, "tool/list", %{}, @list_timeout_ms) do
      {:ok, %{"tools" => tools}} when is_list(tools) ->
        for %{"name" => name, "description" => description, "inputSchema" => %{} = schema} <-
              tools,
            is_binary(name) and name =~ @name do
          %{
            identifier: identifier,
            name: name,
            offered_as: "#{handle}__#{name}",
            description: description,
            input_schema: schema
          }
        end

      other ->
        {:error, {:failed, message}} = Client.failed(other, identifier)
        Logger.warning("Could not list the tools of Extension #{identifier}: #{message}")
        []
    end
  end

  def call_tool(workbench_id, %{identifier: identifier, name: name}, arguments) do
    params = %{workbenchId: workbench_id, name: name, arguments: arguments}

    case Client.request(identifier, "tool/call", params, @timeout_ms) do
      {:ok, %{"result" => result}} -> {:ok, result}
      other -> Client.failed(other, identifier)
    end
  end
end
