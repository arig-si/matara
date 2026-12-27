defmodule Matara.Execution do
  @moduledoc "Runs sessions: conversations with a Harness, each on a Workbench of its own. It publishes what happens to them."
  @behaviour Bodyguard.Policy

  alias Matara.Execution.Decisions
  alias Matara.Execution.ExtensionTools
  alias Matara.Execution.Media
  alias Matara.Execution.Sessions
  alias Matara.Execution.Web

  defdelegate authorize(action, scope, params), to: Matara.Execution.Policy

  defdelegate partition_name, to: Matara.Execution.Partition, as: :name
  defdelegate decode_event(recorded_event), to: Matara.Execution.Codec, as: :decode

  defdelegate new_session_id, to: Matara.Ids

  @doc "Asks for a session under an id the caller chose, so asking again changes nothing."
  defdelegate open_session(attrs), to: Sessions, as: :open

  @doc "Hands a session its next prompt. It is refused as `:stale` when the session has published an event after `version`, the version of the last one the caller heard."
  defdelegate prompt_session(session_id, version, text), to: Sessions, as: :prompt

  defdelegate close_session(session_id), to: Sessions, as: :close
  defdelegate fetch_open_session(session_id), to: Sessions, as: :fetch_open

  def list_media_models(scope, request) do
    with :ok <- Bodyguard.permit(__MODULE__, :read_media_models, scope),
         do: Media.list_models(request)
  end

  def get_media_model(scope, model) do
    with :ok <- Bodyguard.permit(__MODULE__, :read_media_models, scope),
         do: Media.get_model(model)
  end

  def generate_media(scope, request) do
    with :ok <- Bodyguard.permit(__MODULE__, :generate_media, scope),
         do: Media.generate(scope, request)
  end

  @doc "The names of the Web Providers that can `:search` and of those that can `:fetch` now."
  def web_provider_names(scope) do
    with :ok <- Bodyguard.permit(__MODULE__, :search_web, scope),
         do: {:ok, Web.provider_names()}
  end

  @doc "The tools of their own that Extensions bring to a Harness now."
  def extension_tools(scope) do
    with :ok <- Bodyguard.permit(__MODULE__, :list_extension_tools, scope),
         do: {:ok, ExtensionTools.list()}
  end

  def call_extension_tool(scope, tool, arguments) do
    with :ok <- Bodyguard.permit(__MODULE__, :call_extension_tool, scope),
         do: ExtensionTools.call(scope, tool, arguments)
  end

  def search_web(scope, request) do
    with :ok <- Bodyguard.permit(__MODULE__, :search_web, scope),
         do: Web.search(request)
  end

  def fetch_web_page(scope, request) do
    with :ok <- Bodyguard.permit(__MODULE__, :fetch_web_page, scope),
         do: Web.fetch(scope, request)
  end

  def decision_providers(scope) do
    with :ok <- Bodyguard.permit(__MODULE__, :list_decision_providers, scope),
         do: {:ok, Decisions.providers()}
  end

  def decide(scope, request) do
    with :ok <- Bodyguard.permit(__MODULE__, :decide, scope),
         do: Decisions.decide(scope, request)
  end
end
