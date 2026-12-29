defmodule Matara.Execution do
  @moduledoc "Places Work Items on Workbenches and runs a Harness in each. It keeps what happens in the session of each Harness, and tells when something did."
  @behaviour Bodyguard.Policy

  alias Matara.Access.AccessToken
  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Execution.Decisions
  alias Matara.Execution.Dispatcher
  alias Matara.Execution.Events
  alias Matara.Execution.ExtensionTools
  alias Matara.Execution.Harnesses
  alias Matara.Execution.Media
  alias Matara.Execution.TreeConfig
  alias Matara.Execution.Web
  alias Matara.Execution.Workbenches
  alias Matara.Execution.WorkItemEvents

  defdelegate authorize(action, scope, params), to: Matara.Execution.Policy

  def authenticate_token(%AccessToken{
        id: token_id,
        principal: %Principal{kind: "worker", id: work_item_id}
      }), do: {:ok, %{Scope.worker(work_item_id) | token_id: token_id}}

  def subscribe_harnesses(scope) do
    with :ok <- Bodyguard.permit(__MODULE__, :read_harnesses, scope), do: Events.subscribe()
  end

  def fetch_harness(scope, harness_id, heard) do
    with :ok <- Bodyguard.permit(__MODULE__, :read_harnesses, scope),
         do: Harnesses.fetch(harness_id, heard)
  end

  def start_session(scope, harness_id, instructions) do
    with :ok <- Bodyguard.permit(__MODULE__, :start_session, scope),
         do: Harnesses.start_session(harness_id, instructions)
  end

  def prompt(scope, harness_id, version, text) do
    with :ok <- Bodyguard.permit(__MODULE__, :prompt, scope),
         do: Harnesses.prompt(harness_id, version, text)
  end

  def list_workbenches(scope) do
    with :ok <- Bodyguard.permit(__MODULE__, :read_workbenches, scope),
         do: {:ok, Workbenches.list()}
  end

  def fetch_workbench_for_work_item(scope, work_item_id) do
    with :ok <- Bodyguard.permit(__MODULE__, :read_workbenches, scope),
         do: Workbenches.fetch_for_work_item(work_item_id)
  end

  def list_media_models(scope, request) do
    with :ok <- Bodyguard.permit(__MODULE__, :read_media_models, scope),
         do: Media.list_models(request)
  end

  def get_media_model(scope, model) do
    with :ok <- Bodyguard.permit(__MODULE__, :read_media_models, scope),
         do: Media.get_model(model)
  end

  def generate_media(scope, work_item_id, request) do
    with :ok <- Bodyguard.permit(__MODULE__, :generate_media, scope, work_item_id),
         do: Media.generate(work_item_id, request)
  end

  @doc "The names of the Web Providers that can `:search` and of those that can `:fetch` now."
  def web_provider_names(scope) do
    with :ok <- Bodyguard.permit(__MODULE__, :search_web, scope),
         do: {:ok, Web.provider_names()}
  end

  @doc "The tools of their own that Extensions bring to LLM Workers now."
  def extension_tools(scope) do
    with :ok <- Bodyguard.permit(__MODULE__, :list_extension_tools, scope),
         do: {:ok, ExtensionTools.list()}
  end

  def call_extension_tool(scope, work_item_id, tool, arguments) do
    with :ok <- Bodyguard.permit(__MODULE__, :call_extension_tool, scope, work_item_id),
         do: ExtensionTools.call(work_item_id, tool, arguments)
  end

  def search_web(scope, request) do
    with :ok <- Bodyguard.permit(__MODULE__, :search_web, scope),
         do: Web.search(request)
  end

  def fetch_web_page(scope, work_item_id, request) do
    with :ok <- Bodyguard.permit(__MODULE__, :fetch_web_page, scope, work_item_id),
         do: Web.fetch(work_item_id, request)
  end

  def decision_providers(scope) do
    with :ok <- Bodyguard.permit(__MODULE__, :list_decision_providers, scope),
         do: {:ok, Decisions.providers()}
  end

  def decide(scope, work_item_id, request) do
    with :ok <- Bodyguard.permit(__MODULE__, :decide, scope, work_item_id),
         do: Decisions.decide(work_item_id, request)
  end

  def subscribe_work_item(scope, work_item_id) do
    with :ok <- Bodyguard.permit(__MODULE__, :read_workbenches, scope),
         do: WorkItemEvents.subscribe(work_item_id)
  end

  defdelegate unsubscribe_work_item(work_item_id), to: WorkItemEvents, as: :unsubscribe

  def ensure_work_item(work_item_id, options \\ TreeConfig.default()),
    do: Dispatcher.ensure(options, work_item_id)
end
