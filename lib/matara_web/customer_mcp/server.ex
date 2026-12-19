defmodule MataraWeb.CustomerMcp.Server do
  @moduledoc false

  use Anubis.Server,
    name: "matara-customer",
    version: "0.3.0",
    capabilities: [:tools],
    protocol_versions: ~w(2025-03-26 2025-06-18 2025-11-25 2026-07-28)

  import MataraWeb.CustomerMcp.ToolResponse, only: [tool_response: 2]

  alias Anubis.Server.Component.Tool
  alias Matara.Input
  alias MataraWeb.CustomerMcp.Tools

  component Tools.GetWorkOrder
  component Tools.ListFloors

  @impl Anubis.Server
  def server_tools(components, _frame) do
    components ++
      Enum.map(Tools.definitions(), fn definition ->
        %Tool{
          name: definition.name,
          description: definition.description,
          input_schema: definition.inputSchema,
          validate_input: &{:ok, &1}
        }
      end)
  end

  @impl Anubis.Server
  def handle_tool_call(name, args, frame) do
    result =
      try do
        Tools.call(frame.assigns.current_scope, name, args)
      rescue
        Ecto.NoResultsError -> {:error, :not_found}
        Ecto.Query.CastError -> Input.invalid_input(:id, "is invalid")
      end

    {:reply, tool_response(result, frame), frame}
  end
end
