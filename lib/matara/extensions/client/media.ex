defmodule Matara.Extensions.Client.Media do
  @moduledoc false

  alias Matara.Extensions.Client

  @lookup_timeout_ms to_timeout(second: 30)
  @generate_timeout_ms to_timeout(minute: 10)

  def list_media_models(identifier, handle, cursor, params) do
    params = if cursor, do: Map.put(params, :cursor, cursor), else: params

    case Client.request(identifier, "mediaModel/list", params, @lookup_timeout_ms) do
      {:ok, %{"models" => models} = result} when is_list(models) ->
        models =
          for %{"name" => name, "kind" => kind, "description" => description} <- models do
            %{model: "#{handle}/#{name}", kind: kind, description: description}
          end

        {:ok, models, result["nextCursor"]}

      other ->
        Client.failed(other, identifier)
    end
  end

  def get_media_model(identifier, name) do
    case Client.request(identifier, "mediaModel/get", %{model: name}, @lookup_timeout_ms) do
      {:ok, %{"inputSchema" => %{} = input_schema, "returns" => returns}} ->
        {:ok, %{input_schema: input_schema, returns: returns}}

      other ->
        Client.failed(other, identifier)
    end
  end

  def generate_media(identifier, workbench_id, name, input, folder) do
    params = %{
      workbenchId: workbench_id,
      model: name,
      input: input,
      folder: folder
    }

    case Client.request(identifier, "media/generate", params, @generate_timeout_ms) do
      {:ok, %{"files" => files} = result} when is_list(files) ->
        files =
          for %{"path" => path, "mediaType" => media_type} <- files,
              do: %{path: path, media_type: media_type}

        {:ok, %{files: files, data: result["data"] || %{}}}

      other ->
        Client.failed(other, identifier)
    end
  end
end
