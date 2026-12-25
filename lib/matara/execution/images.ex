defmodule Matara.Execution.Images do
  @moduledoc "The images Extensions make for the agent of a Work Item."

  alias JSONRPC.Error
  alias Matara.Execution.Workbenches
  alias Matara.Extensions

  @timeout_ms to_timeout(minute: 10)

  def generate(work_item_id, request) do
    with {:ok, identifier, model} <- choose(request[:model]),
         {:ok, workbench} <- Workbenches.fetch_for_work_item(work_item_id) do
      params = %{
        workbenchId: to_string(workbench.id),
        model: model.name,
        prompt: request.prompt,
        path: request[:path] || default_path()
      }

      options =
        for {name, value} <- [aspectRatio: request[:aspect], resolution: request[:resolution]],
            value,
            into: %{},
            do: {name, value}

      identifier
      |> Extensions.request("image/generate", Map.merge(params, options), @timeout_ms)
      |> outcome(identifier)
    end
  end

  defp choose(nil) do
    case Extensions.image_models() do
      [{identifier, model} | _] -> {:ok, identifier, model}
      [] -> {:error, {:rule, "No image model is available"}}
    end
  end

  defp choose(name) do
    Enum.find_value(
      Extensions.image_models(),
      {:error, {:rule, "No image model is named #{name}"}},
      fn {identifier, model} -> if model.name == name, do: {:ok, identifier, model} end
    )
  end

  defp default_path, do: "images/" <> Base.encode32(:crypto.strong_rand_bytes(5), case: :lower)

  defp outcome({:ok, %{"path" => path}}, _identifier) when is_binary(path), do: {:ok, path}

  defp outcome({:ok, _result}, identifier),
    do: {:error, {:failed, "Extension #{identifier} did not say where the image is"}}

  defp outcome({:error, %Error{message: message}}, _identifier), do: {:error, {:failed, message}}

  defp outcome({:error, :timeout}, identifier),
    do: {:error, {:failed, "Extension #{identifier} did not answer in time"}}

  defp outcome({:error, :not_connected}, identifier),
    do: {:error, {:failed, "Extension #{identifier} is unavailable"}}

  defp outcome({:error, :too_large}, _identifier),
    do: {:error, {:failed, "The prompt is too large"}}
end
