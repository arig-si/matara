defmodule Matara.Execution.Web do
  @moduledoc "The web search and page reading Extensions give the agent of a Work Item."

  import Matara.Execution.ExtensionFailure, only: [failed: 2]

  alias Matara.Execution.Workbenches
  alias Matara.Extensions

  require Logger

  @list_timeout_ms to_timeout(second: 10)
  @timeout_ms to_timeout(minute: 2)
  @none_available "No web provider is available on this installation now. You can report this if you cannot complete your Work Item without it."

  def provider_names do
    providers = list_providers()

    Map.new([:search, :fetch], fn capability ->
      {capability, providers |> able_to(capability) |> Enum.map(& &1.name)}
    end)
  end

  defp able_to(providers, capability) do
    providers
    |> Enum.filter(& &1[capability])
    |> Enum.uniq_by(& &1.name)
  end

  defp list_providers do
    Extensions.web_provider_extensions()
    |> Task.async_stream(&providers/1, timeout: :infinity)
    |> Enum.flat_map(fn {:ok, providers} -> providers end)
    |> Enum.sort_by(&{&1.name, &1.identifier})
  end

  defp providers(identifier) do
    case Extensions.request(identifier, "webProvider/list", %{}, @list_timeout_ms) do
      {:ok, %{"providers" => providers}} when is_list(providers) ->
        for %{"name" => name, "search" => search, "fetch" => fetch} <- providers,
            do: %{identifier: identifier, name: name, search: search, fetch: fetch}

      other ->
        {:error, {:failed, message}} = failed(other, identifier)
        Logger.warning("Could not list the Web Providers of Extension #{identifier}: #{message}")
        []
    end
  end

  def search(%{query: query, limit: limit} = request) do
    with {:ok, providers} <- choose(:search, request[:provider]),
         {:ok, found, failures} <- ask_in_turn(providers, &search(&1, query, limit)) do
      {:ok, if(failures == [], do: found, else: Map.put(found, :errors, failures))}
    end
  end

  defp search(provider, query, limit) do
    params = %{query: query, limit: limit, provider: provider.name}

    case Extensions.request(provider.identifier, "web/search", params, @timeout_ms) do
      {:ok, %{"results" => results} = result} when is_list(results) ->
        results =
          for %{"title" => title, "url" => url, "snippet" => snippet} <- results,
              do: %{title: title, url: url, snippet: snippet}

        {:ok, with_answer(%{results: results}, result["answer"])}

      other ->
        failed(other, provider.identifier)
    end
  end

  defp with_answer(found, nil), do: found
  defp with_answer(found, answer), do: Map.put(found, :answer, answer)

  def fetch(work_item_id, %{url: url} = request) do
    with {:ok, workbench} <- Workbenches.fetch_for_work_item(work_item_id),
         {:ok, providers} <- choose(:fetch, request[:provider]),
         {:ok, page, _failures} <-
           ask_in_turn(providers, &fetch(&1, to_string(workbench.id), url)) do
      {:ok, page}
    end
  end

  defp fetch(provider, workbench_id, url) do
    params = %{workbenchId: workbench_id, url: url, provider: provider.name}

    case Extensions.request(provider.identifier, "web/fetch", params, @timeout_ms) do
      {:ok, %{"title" => title, "text" => text}} -> {:ok, %{title: title, text: text}}
      {:ok, %{"title" => title, "path" => path}} -> {:ok, %{title: title, path: path}}
      other -> failed(other, provider.identifier)
    end
  end

  defp choose(capability, name), do: list_providers() |> able_to(capability) |> named(name)

  defp named([], _name), do: {:error, {:rule, @none_available}}
  defp named(providers, nil), do: {:ok, providers}

  defp named(providers, name) do
    case Enum.filter(providers, &(&1.name == name)) do
      [] -> {:error, {:rule, "No web provider for this is named #{name}"}}
      chosen -> {:ok, chosen}
    end
  end

  defp ask_in_turn(providers, ask) do
    asked =
      Enum.reduce_while(providers, [], fn provider, failures ->
        case ask.(provider) do
          {:ok, answer} ->
            {:halt, {:ok, Map.put(answer, :provider, provider.name), Enum.reverse(failures)}}

          {:error, {:failed, message}} ->
            {:cont, [message | failures]}
        end
      end)

    with failures when is_list(failures) <- asked,
         do: {:error, {:failed, failures |> Enum.reverse() |> Enum.join("\n")}}
  end
end
