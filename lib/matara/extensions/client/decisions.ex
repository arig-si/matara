defmodule Matara.Extensions.Client.Decisions do
  @moduledoc false

  alias Matara.Extensions.Client

  require Logger

  @list_timeout_ms to_timeout(second: 10)
  @timeout_ms to_timeout(minute: 2)

  def list_decision_providers(identifier) do
    case Client.request(identifier, "decisionProvider/list", %{}, @list_timeout_ms) do
      {:ok, %{"providers" => providers}} when is_list(providers) ->
        for %{"name" => name, "images" => images, "video" => video} <- providers,
            do: %{identifier: identifier, name: name, images: images, video: video}

      other ->
        {:error, {:failed, message}} = Client.failed(other, identifier)

        Logger.warning(
          "Could not list the Decision Providers of Extension #{identifier}: #{message}"
        )

        []
    end
  end

  def decide(provider, workbench_id, %{state: state, questions: questions} = request) do
    params = %{
      workbenchId: workbench_id,
      state: state,
      files: request[:files] || [],
      questions: questions,
      provider: provider.name
    }

    case Client.request(provider.identifier, "decision/decide", params, @timeout_ms) do
      {:ok, %{"answers" => answers}} when is_map(answers) ->
        {:ok, %{answers: answers, provider: provider.name}}

      other ->
        Client.failed(other, provider.identifier)
    end
  end
end
