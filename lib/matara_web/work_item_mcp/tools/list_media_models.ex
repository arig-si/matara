defmodule MataraWeb.WorkItemMcp.Tools.ListMediaModels do
  @moduledoc "List the media models you can generate images, videos, audio and 3D models with: what each makes and what it is for. These are not language models. Then read what a model takes with get_media_model and run it with generate_media. `errors` says which models could not be listed and why."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias Matara.Execution

  schema do
    field :kind, {:enum, ~w(image video audio 3d), type: :string},
      description: "Only the models that make this. Defaults to all."
  end

  @impl true
  def execute(params, frame), do: reply(frame, &Execution.list_media_models(&1, params[:kind]))
end
