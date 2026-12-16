defmodule MataraWeb.CustomerMcp.Tools.ListFloors do
  @moduledoc "Find the Floor for a new Work Order. Choose a row by name and use its id as create_work_order.floor_id. Follow next_after with after until null if needed."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.CustomerMcp.ToolResponse, only: [tool_response: 2]

  alias Matara.CrossContext

  schema do
    field :limit, :integer,
      min: 1,
      max: 100,
      default: 50,
      description: "Number of entries per page, from 1 to 100. Defaults to 50."

    field :after, :string,
      format: "uuid",
      description: "Floor UUID from next_after. Returns rows strictly after this UUID."
  end

  @impl true
  def execute(params, frame) do
    result = CrossContext.list_floors(frame.assigns.current_scope, params)
    {:reply, tool_response(result, frame), frame}
  end
end
