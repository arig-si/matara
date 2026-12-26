defmodule Matara.Execution do
  @moduledoc "Places Work Items on Workbenches and drives their agents."
  @behaviour Bodyguard.Policy

  alias Matara.Access.AccessToken
  alias Matara.Access.Principal
  alias Matara.Execution.Dispatcher
  alias Matara.Execution.Media
  alias Matara.Execution.TreeConfig
  alias Matara.Execution.Workbenches
  alias Matara.Execution.WorkerScope
  alias Matara.Execution.WorkItemEvents

  defdelegate authorize(action, scope, params), to: Matara.Execution.Policy

  def authenticate_token(%AccessToken{
        id: token_id,
        principal: %Principal{kind: "worker", id: work_item_id}
      }), do: {:ok, %{WorkerScope.scope(work_item_id) | token_id: token_id}}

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

  def subscribe_work_item(scope, work_item_id) do
    with :ok <- Bodyguard.permit(__MODULE__, :read_workbenches, scope),
         do: WorkItemEvents.subscribe(work_item_id)
  end

  defdelegate unsubscribe_work_item(work_item_id), to: WorkItemEvents, as: :unsubscribe

  def ensure_work_item(work_item_id, options \\ TreeConfig.default()),
    do: Dispatcher.ensure(options, work_item_id)
end
