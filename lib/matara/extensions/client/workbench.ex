defmodule Matara.Extensions.Client.Workbench do
  @moduledoc false

  alias JSONRPC.Error
  alias Matara.Extensions.Client
  alias Matara.Extensions.Connections

  @hook "workbench/prepare"
  @hook_timeout_ms to_timeout(hour: 1)

  def prepares_workbench?(announcement), do: @hook in announcement.hooks

  def prepare_workbench(identifier, context, connection_manager) do
    params = %{
      workbenchId: context.workbench_id,
      workItemId: context.work_item_id,
      workOrderId: context.work_order_id,
      floor: context.floor,
      revision: context.revision,
      station: context.station,
      harness: context.harness,
      configuration: context.configuration
    }

    case Client.request(identifier, @hook, params, @hook_timeout_ms, connection_manager) do
      {:error, %Error{code: code, message: message}} -> {:error, {:refused, code, message}}
      reply -> reply
    end
  end

  def workbench_destroyed(workbench_id, connection_manager) do
    for %{identifier: identifier, events: events} <- Connections.connected(connection_manager),
        "workbench/destroyed" in events do
      params = %{workbenchId: workbench_id}
      Client.notify(identifier, "workbench/destroyed", params, connection_manager)
    end
  end
end
