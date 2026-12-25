defmodule Matara.Execution.Media do
  @moduledoc "The images, videos and audio Extensions generate for the agent of a Work Item."

  alias JSONRPC.Error
  alias Matara.Execution.Workbenches
  alias Matara.Extensions

  @lookup_timeout_ms to_timeout(second: 30)
  @generate_timeout_ms to_timeout(minute: 10)

  def list_models(kind) do
    params = if kind, do: %{kind: kind}, else: %{}

    {models, errors} =
      Extensions.media_model_extensions()
      |> Enum.map(&list_models(&1, params))
      |> Enum.split_with(&match?({:ok, _models}, &1))

    {:ok,
     %{
       models: Enum.flat_map(models, fn {:ok, models} -> models end),
       errors: Enum.map(errors, fn {:error, {:failed, message}} -> message end)
     }}
  end

  defp list_models(identifier, params) do
    case Extensions.request(identifier, "mediaModel/list", params, @lookup_timeout_ms) do
      {:ok, %{"models" => models}} when is_list(models) ->
        {:ok,
         for %{"name" => name, "kind" => kind, "description" => description} <- models do
           %{model: "#{identifier}/#{name}", kind: kind, description: description}
         end}

      other ->
        failed(other, identifier)
    end
  end

  def get_model(model) do
    with {:ok, identifier, name} <- find(model),
         do: get_model(identifier, name)
  end

  defp get_model(identifier, name) do
    case Extensions.request(identifier, "mediaModel/get", %{model: name}, @lookup_timeout_ms) do
      {:ok, %{"inputSchema" => %{} = input_schema, "returns" => returns}} ->
        {:ok, %{input_schema: input_schema, returns: returns}}

      other ->
        failed(other, identifier)
    end
  end

  def generate(work_item_id, %{model: model, input: input} = request) do
    with {:ok, identifier, name} <- find(model),
         {:ok, %{input_schema: input_schema}} <- get_model(identifier, name),
         :ok <- check(input, input_schema, identifier),
         {:ok, workbench} <- Workbenches.fetch_for_work_item(work_item_id) do
      params = %{
        workbenchId: to_string(workbench.id),
        model: name,
        input: input,
        folder: request[:folder] || default_folder()
      }

      case Extensions.request(identifier, "media/generate", params, @generate_timeout_ms) do
        {:ok, %{"files" => files} = result} when is_list(files) ->
          files =
            for %{"path" => path, "mediaType" => media_type} <- files,
                do: %{path: path, media_type: media_type}

          {:ok, %{files: files, data: result["data"] || %{}}}

        other ->
          failed(other, identifier)
      end
    end
  end

  defp find(model) do
    with [identifier, name] <- String.split(model, "/", parts: 2),
         true <- identifier in Extensions.media_model_extensions() do
      {:ok, identifier, name}
    else
      _unknown -> {:error, {:rule, "No media model is named #{model}"}}
    end
  end

  defp check(input, input_schema, identifier) do
    with {:ok, root} <- JSV.build(input_schema),
         {:ok, _input} <- JSV.validate(input, root, cast: false) do
      :ok
    else
      {:error, %JSV.ValidationError{} = error} ->
        {:error, {:invalid_input, error |> JSV.normalize_error() |> messages()}}

      {:error, _unusable_schema} ->
        {:error, {:failed, "Extension #{identifier} gave an input schema Matara cannot read"}}
    end
  end

  defp messages(%{details: details}) do
    for %{errors: errors, instanceLocation: "#" <> location} <- details,
        error <- errors,
        {field, messages} <- [{"input" <> location, [error.message]} | nested(error)],
        reduce: %{} do
      fields -> Map.update(fields, field, messages, &Enum.uniq(&1 ++ messages))
    end
  end

  defp nested(%{details: _details} = error), do: Enum.to_list(messages(error))
  defp nested(_error), do: []

  defp default_folder,
    do: "generated/" <> Base.encode32(:crypto.strong_rand_bytes(5), case: :lower)

  defp failed({:ok, _result}, identifier),
    do: {:error, {:failed, "Extension #{identifier} gave an answer Matara cannot read"}}

  defp failed({:error, %Error{message: message}}, _identifier), do: {:error, {:failed, message}}

  defp failed({:error, :timeout}, identifier),
    do: {:error, {:failed, "Extension #{identifier} did not answer in time"}}

  defp failed({:error, :not_connected}, identifier),
    do: {:error, {:failed, "Extension #{identifier} is unavailable"}}

  defp failed({:error, :too_large}, _identifier),
    do: {:error, {:failed, "The input is too large"}}
end
