defmodule MataraWeb.WorkItemMcp.Tools.GenerateMedia do
  @moduledoc "Generate images, videos, audio or 3D models with a media model and save them in your Workbench. Waits until they are there. Returns the path and media type of each file, and in data what else the provider gave, such as an id to use in a later input."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias Matara.Execution

  schema do
    field :model, :string,
      required: true,
      description: "The model, as list_media_models gives it."

    field :input, :map,
      required: true,
      description: "The model's own input. It must fit the input_schema get_media_model gives."

    field :folder, :string,
      description:
        "The Workbench folder to save the files in. Defaults to a new one in generated/."
  end

  @impl true
  def execute(params, frame),
    do: reply(frame, &Execution.generate_media(&1, &1.subject_id, params))
end
