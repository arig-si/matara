defmodule MataraWeb.WorkItemMcp.Tools.GetMediaModel do
  @moduledoc "Read what a media model takes and gives back: input_schema is the JSON Schema of the input for generate_media, and returns says what comes back. Each model has its own input."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias Matara.Execution

  schema do
    field :model, :string,
      required: true,
      description: "The model, as list_media_models gives it."
  end

  @impl true
  def execute(params, frame), do: reply(frame, &Execution.get_media_model(&1, params.model))
end
