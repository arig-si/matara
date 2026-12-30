defmodule Matara.Execution.Web do
  @moduledoc "The web search and page reading Extensions give the agent of a Work Item."

  alias Matara.Execution.Workbenches
  alias Matara.Extensions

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
    |> Task.async_stream(&Extensions.list_web_providers/1, timeout: :infinity)
    |> Enum.flat_map(fn {:ok, providers} -> providers end)
    |> Enum.sort_by(&{&1.name, &1.identifier})
  end

  def search(%{query: query, limit: limit} = request) do
    with {:ok, providers} <- choose(:search, request[:provider]),
         {:ok, found, failures} <-
           ask_in_turn(providers, &Extensions.search_web(&1, query, limit)) do
      {:ok, if(failures == [], do: found, else: Map.put(found, :errors, failures))}
    end
  end

  def fetch(work_item_id, %{url: url} = request) do
    with {:ok, workbench} <- Workbenches.fetch_for_work_item(work_item_id),
         {:ok, providers} <- choose(:fetch, request[:provider]),
         {:ok, page, _failures} <-
           ask_in_turn(providers, &Extensions.fetch_web_page(&1, to_string(workbench.id), url)) do
      {:ok, page}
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
