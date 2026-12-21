defmodule MataraWeb.WorkItemMcp.Tools.Stations do
  @moduledoc "List the Stations you send to, with their Profiles. Use a station name as the supplier of create_work_item."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.OpenApiRender, only: [render: 2]
  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias Matara.OpenApiSchema.HandoffDestinationResponse
  alias Matara.Work

  schema do
    %{}
  end

  @impl true
  def execute(_params, frame) do
    reply(frame, fn scope ->
      with {:ok, view} <- Work.fetch_worker_view(scope, scope.subject_id),
           do:
             {:ok, %{"data" => Enum.map(view.stations, &render(&1, HandoffDestinationResponse))}}
    end)
  end
end
