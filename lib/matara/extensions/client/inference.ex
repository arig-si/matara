defmodule Matara.Extensions.Client.Inference do
  @moduledoc "Asks the Extension a Station names for the model its agent uses."

  alias JSONRPC.Error
  alias Matara.Extensions.Client
  alias Matara.Extensions.Registrations

  def get_inference(identifier, work_item_id, model, timeout, connection_manager) do
    params = %{workItemId: work_item_id, model: model}

    case Client.request(identifier, "inference/get", params, timeout, connection_manager) do
      {:ok, result} -> inference(identifier, result)
      {:error, %Error{code: code, message: message}} -> {:error, {:refused, code, message}}
      {:error, _no_answer} -> unanswered(identifier)
    end
  end

  defp inference(identifier, %{
         "path" => "/" <> _ = path,
         "api" => api,
         "key" => key,
         "model" => %{"id" => _} = model
       })
       when is_binary(api) and is_binary(key),
       do: {:ok, %{path: "/ext/#{identifier}#{path}", api: api, key: key, model: model}}

  defp inference(_identifier, _result), do: {:error, :invalid_answer}

  defp unanswered(identifier) do
    case Registrations.enabled_by_identifier([identifier]) do
      %{^identifier => true} -> {:error, :not_connected}
      %{^identifier => false} -> {:error, :disabled}
      _unregistered -> {:error, :unregistered}
    end
  end
end
