defmodule Matara.Execution.Decisions do
  @moduledoc false

  import Matara.Execution.ExtensionFailure, only: [failed: 2]

  alias Matara.Execution.Workbenches
  alias Matara.Extensions

  require Logger

  @list_timeout_ms to_timeout(second: 10)
  @timeout_ms to_timeout(minute: 2)
  @none_available "No decision provider is available on this installation now. You can report this if you cannot complete your Work Item without it."

  def providers do
    Extensions.decision_provider_extensions()
    |> Task.async_stream(&providers/1, timeout: :infinity)
    |> Enum.flat_map(fn {:ok, providers} -> providers end)
    |> Enum.sort_by(&{&1.name, &1.identifier})
    |> Enum.uniq_by(& &1.name)
  end

  defp providers(identifier) do
    case Extensions.request(identifier, "decisionProvider/list", %{}, @list_timeout_ms) do
      {:ok, %{"providers" => providers}} when is_list(providers) ->
        for %{"name" => name, "images" => images, "video" => video} <- providers,
            do: %{identifier: identifier, name: name, images: images, video: video}

      other ->
        {:error, {:failed, message}} = failed(other, identifier)

        Logger.warning(
          "Could not list the Decision Providers of Extension #{identifier}: #{message}"
        )

        []
    end
  end

  def decide(work_item_id, %{state: state, questions: questions} = request) do
    with :ok <- answerable(questions),
         {:ok, workbench} <- Workbenches.fetch_for_work_item(work_item_id),
         {:ok, provider} <- named(providers(), request[:provider]) do
      params = %{
        workbenchId: to_string(workbench.id),
        state: state,
        files: request[:files] || [],
        questions: questions,
        provider: provider.name
      }

      case Extensions.request(provider.identifier, "decision/decide", params, @timeout_ms) do
        {:ok, %{"answers" => answers}} when is_map(answers) ->
          {:ok, %{answers: answers, provider: provider.name}}

        other ->
          failed(other, provider.identifier)
      end
    end
  end

  defp answerable(questions) when map_size(questions) == 0,
    do: {:error, {:rule, "Ask at least one question"}}

  defp answerable(questions) do
    case Enum.find(questions, fn {_id, question} -> not criteria_fit?(question) end) do
      nil -> :ok
      {id, question} -> {:error, {:rule, "Question #{id}: #{needed(question["type"])}"}}
    end
  end

  defp criteria_fit?(%{"type" => "noul"} = question), do: not is_map_key(question, "criteria")

  defp criteria_fit?(%{"type" => "choice", "criteria" => criteria}),
    do: is_map(criteria) and map_size(criteria) > 0

  defp criteria_fit?(%{"type" => "score", "criteria" => criteria}),
    do: is_list(criteria) and criteria != []

  defp criteria_fit?(_question), do: false

  defp needed("noul"), do: "a noul takes no criteria"
  defp needed("choice"), do: "a choice needs criteria, a map of each option to what it means"

  defp needed("score"),
    do: "a score needs criteria, the list of its levels from lowest to highest"

  defp named([], _name), do: {:error, {:rule, @none_available}}
  defp named([provider | _], nil), do: {:ok, provider}

  defp named(providers, name) do
    case Enum.find(providers, &(&1.name == name)) do
      nil -> {:error, {:rule, "No decision provider is named #{name}"}}
      provider -> {:ok, provider}
    end
  end
end
