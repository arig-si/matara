defmodule Matara.Extensions.Client.Web do
  @moduledoc false

  alias Matara.Extensions.Client

  require Logger

  @list_timeout_ms to_timeout(second: 10)
  @timeout_ms to_timeout(minute: 2)

  def list_web_providers(identifier) do
    case Client.request(identifier, "webProvider/list", %{}, @list_timeout_ms) do
      {:ok, %{"providers" => providers}} when is_list(providers) ->
        for %{"name" => name, "search" => search, "fetch" => fetch} <- providers,
            do: %{identifier: identifier, name: name, search: search, fetch: fetch}

      other ->
        {:error, {:failed, message}} = Client.failed(other, identifier)
        Logger.warning("Could not list the Web Providers of Extension #{identifier}: #{message}")
        []
    end
  end

  def search_web(provider, query, limit) do
    params = %{query: query, limit: limit, provider: provider.name}

    case Client.request(provider.identifier, "web/search", params, @timeout_ms) do
      {:ok, %{"results" => results} = result} when is_list(results) ->
        results =
          for %{"title" => title, "url" => url, "snippet" => snippet} <- results,
              do: %{title: title, url: url, snippet: snippet}

        {:ok, with_answer(%{results: results}, result["answer"])}

      other ->
        Client.failed(other, provider.identifier)
    end
  end

  defp with_answer(found, nil), do: found
  defp with_answer(found, answer), do: Map.put(found, :answer, answer)

  def fetch_web_page(provider, workbench_id, url) do
    params = %{workbenchId: workbench_id, url: url, provider: provider.name}

    case Client.request(provider.identifier, "web/fetch", params, @timeout_ms) do
      {:ok, %{"title" => title, "text" => text}} -> {:ok, %{title: title, text: text}}
      {:ok, %{"title" => title, "path" => path}} -> {:ok, %{title: title, path: path}}
      other -> Client.failed(other, provider.identifier)
    end
  end
end
