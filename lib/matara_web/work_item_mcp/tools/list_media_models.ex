defmodule MataraWeb.WorkItemMcp.Tools.ListMediaModels do
  @moduledoc "Find a media model to generate images, videos, audio or 3D models with. Returns what each model makes and what it is for, 25 at a time; there may be hundreds, so search with query. These are not language models. next_cursor is there when there are more. Then read what a model takes with get_media_model and run it with generate_media. `errors` says which models could not be listed and why."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias Matara.Execution

  schema do
    field :kind, {:enum, ~w(image video audio 3d), type: :string},
      description: "Only the models that make this. Defaults to all."

    field :query, :string,
      description: "What you are looking for, in your own words. The best matches come first."

    field :cursor, :string,
      description: "The next_cursor of the page before, given with the same kind and query."
  end

  @impl true
  def execute(params, frame), do: reply(frame, &Execution.list_media_models(&1, params))
end
