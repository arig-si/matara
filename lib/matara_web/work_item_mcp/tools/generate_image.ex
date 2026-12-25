defmodule MataraWeb.WorkItemMcp.Tools.GenerateImage do
  @moduledoc "Generate an image from a prompt and save it in your Workbench. Returns the path of the image."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias Matara.Execution

  schema do
    field :prompt, :string, required: true, description: "What the image shows."

    field :aspect, :string, description: "Aspect ratio as W:H, such as 16:9."

    field :resolution, :string, description: "Resolution, such as 1K, 2K or 4K."

    field :path, :string,
      description:
        "Where to save the image, without a file extension, such as images/cat. The returned path has the extension of the image's format."

    field :model, :string,
      description:
        "Name of the model. Do not set it unless you were asked for a specific model. Defaults to the first available one."
  end

  @impl true
  def execute(params, frame) do
    reply(frame, fn scope ->
      with {:ok, path} <- Execution.generate_image(scope, scope.subject_id, params),
           do: {:ok, %{"path" => path}}
    end)
  end

  def describe(tool, models) do
    lines = Enum.map(models, fn {_identifier, model} -> "\n- " <> describe_model(model) end)
    %{tool | description: "#{tool.description}\n\nAvailable models:#{lines}"}
  end

  defp describe_model(%{name: name, parameters: parameters}) do
    supported =
      for {option, parameter} <- [{"aspect", "aspectRatio"}, {"resolution", "resolution"}],
          [_ | _] = values <- [parameters[parameter]],
          do: "#{option} #{Enum.join(values, ", ")}"

    Enum.join([name | supported], "; ")
  end
end
