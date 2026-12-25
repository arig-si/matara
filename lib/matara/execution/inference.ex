defmodule Matara.Execution.Inference do
  @moduledoc "Asks the Extension a Station names for the model its agent uses."

  alias JSONRPC.Error
  alias Matara.Extensions
  alias Matara.WorkbenchProviders.Inference

  def open(identifier, params, timeout, connection_manager) do
    case Extensions.request(identifier, "inference/open", params, timeout, connection_manager) do
      {:ok,
       %{"path" => "/" <> _ = path, "api" => api, "key" => key, "model" => %{"id" => _} = model}} ->
        path = "/ext/#{identifier}#{path}"
        {:ok, %Inference{path: path, api: api, key: key, model: model}}

      {:ok, _other} ->
        {:error, {:refused, "its answer was not valid"}}

      {:error, %Error{message: message}} ->
        {:error, {:refused, message}}

      {:error, _reason} ->
        {:error, :not_connected}
    end
  end
end
