defmodule Matara.Execution.Setup do
  @moduledoc "The steps of Setup, what happens to a new Workbench before its Harness starts."

  alias JSONRPC.Error
  alias Matara.Execution.TreeConfig
  alias Matara.Extensions
  alias Matara.Floors
  alias Matara.Revisions
  alias Matara.Work
  alias Matara.WorkbenchProviders.Command

  @hook "workbench/prepare"
  @hook_timeout_ms to_timeout(hour: 1)
  @script_timeout_ms to_timeout(hour: 1)
  @git_timeout_ms to_timeout(minute: 1)
  @git_script """
  set -eu
  command -v git >/dev/null || exit 0
  git config --global "url.$MATARA_URL/.insteadOf" "$PUBLIC_URL/"
  git config --global "http.$MATARA_URL/.extraHeader" "Authorization: Bearer $MATARA_TOKEN"
  """

  defmodule Step do
    @moduledoc false
    @enforce_keys [:name, :action]
    defstruct [:name, :action, :task]
  end

  def steps(workbench, %TreeConfig{} = options) do
    with {:ok, extensions} <- Extensions.healthy_connected(options.extensions),
         {:ok, context} <- context(workbench),
         :ok <- declared_are_registered(context.station, extensions) do
      hooks =
        for %{identifier: identifier, hooks: hooks} <- extensions, @hook in hooks do
          extension_hook(identifier, context)
        end

      {:ok, [git(options.endpoint.url()) | hooks] ++ station_script(context)}
    end
  end

  defp declared_are_registered(station, connected) do
    declared = Map.keys(station.extensions)

    case Enum.sort(declared -- Enum.map(connected, & &1.identifier)) do
      [] ->
        :ok

      missing ->
        enabled = Extensions.enabled_by_identifier(missing)
        Enum.find_value(missing, :unhealthy, &not_callable(&1, Map.fetch(enabled, &1)))
    end
  end

  defp not_callable(identifier, :error), do: {:error, {:unregistered, identifier}}
  defp not_callable(identifier, {:ok, false}), do: {:error, {:disabled, identifier}}
  defp not_callable(_identifier, {:ok, true}), do: nil

  def prepare(identifier, params, connection_manager) do
    case Extensions.request(identifier, @hook, params, @hook_timeout_ms, connection_manager) do
      {:error, %Error{code: code, message: message}} -> {:error, {:refused, code, message}}
      reply -> reply
    end
  end

  defp context(%{work_item_id: work_item_id} = workbench) do
    with {:ok, item} <- Work.fetch_work_item(work_item_id),
         %{} = station <- Revisions.station_launch_details([item.station_id])[item.station_id],
         {:ok, floor_name} <-
           Map.fetch(Floors.floor_names([station.floor_id]), station.floor_id) do
      {:ok,
       Map.merge(workbench, %{
         work_order_id: to_string(item.work_order_id),
         floor_name: floor_name,
         station: station
       })}
    else
      _unreadable -> {:error, :not_found}
    end
  end

  def git(public_url) do
    command = %Command{
      command: ["sh", "-s"],
      stdin: @git_script,
      env: %{"PUBLIC_URL" => public_url},
      timeout_ms: @git_timeout_ms
    }

    %Step{name: "the configuration of git", action: {:exec, command}}
  end

  defp extension_hook(identifier, %{station: station} = context) do
    params = %{
      workbenchId: context.workbench_id,
      workItemId: context.work_item_id,
      workOrderId: context.work_order_id,
      floor: %{id: to_string(station.floor_id), name: context.floor_name},
      revision: %{id: to_string(station.revision_id), number: station.revision_number},
      station: station.name,
      harness: context.harness,
      configuration: Map.get(station.extensions, identifier, %{})
    }

    %Step{name: "Extension #{identifier}", action: {:prepare, identifier, params}}
  end

  defp station_script(%{station: %{setup: script}}) when script in [nil, ""], do: []

  defp station_script(%{station: station} = context) do
    command = %Command{
      command: ["sh", "-s"],
      stdin: station.setup,
      env: %{
        "MATARA_WORK_ITEM_ID" => context.work_item_id,
        "MATARA_FLOOR" => context.floor_name,
        "MATARA_REVISION" => Integer.to_string(station.revision_number),
        "MATARA_STATION" => station.name
      },
      timeout_ms: @script_timeout_ms
    }

    [%Step{name: "the Station's setup script", action: {:exec, command}}]
  end
end
