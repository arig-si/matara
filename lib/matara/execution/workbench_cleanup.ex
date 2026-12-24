defmodule Matara.Execution.WorkbenchCleanup do
  @moduledoc "Makes what a Workbench Provider holds agree with what Execution records, deciding with the records and workers of the moment it destroys."

  alias Matara.Access.Scope
  alias Matara.Execution.Dispatcher
  alias Matara.Execution.Telemetry
  alias Matara.Execution.TreeConfig
  alias Matara.Execution.Workbenches
  alias Matara.Execution.WorkItemEvents
  alias Matara.Execution.WorkItemNeeds
  alias Matara.WorkbenchProviders

  @list_ms to_timeout(second: 30)
  @destroy_ms to_timeout(minute: 2)

  def run(%TreeConfig{} = options, provider_id) do
    Telemetry.span(%{provider_id: provider_id}, [:workbench_cleanup], fn ->
      strays = destroy_strays(provider_id)

      released =
        provider_id
        |> Workbenches.list_for_provider()
        |> Enum.count(&release_idle(options, provider_id, &1))

      {:ok, %{destroyed: strays + released}}
    end)
  end

  defp destroy_strays(provider_id) do
    case list(provider_id) do
      {:ok, listed} ->
        recorded = MapSet.new(Workbenches.list_for_provider(provider_id), &to_string(&1.id))

        Enum.count(listed, fn workbench ->
          workbench.id not in recorded and destroy(provider_id, workbench.id) == :ok
        end)

      {:error, _reason} ->
        0
    end
  end

  defp release_idle(options, provider_id, row) do
    work_item_id = to_string(row.work_item_id)

    if Dispatcher.hold(options, work_item_id) == :ok do
      try do
        WorkItemNeeds.fetch(work_item_id) == :unwanted and
          destroy(provider_id, to_string(row.id)) == :ok and destroyed(options, row)
      after
        Dispatcher.release(options, work_item_id)
      end
    else
      false
    end
  end

  defp destroyed(options, row) do
    case Workbenches.delete(row.id, options.extensions) do
      {:ok, deleted} ->
        Telemetry.emit(
          %{
            work_item_id: deleted.work_item_id,
            workbench_id: deleted.id,
            provider_id: deleted.provider_id
          },
          [:workbench, :destroyed],
          %{lifetime: Telemetry.since_recorded(deleted.inserted_at)},
          %{by: :workbench_cleanup}
        )

        WorkItemEvents.publish(
          deleted.work_item_id,
          {:workbench_destroyed, to_string(deleted.id)}
        )

        true

      :none ->
        false
    end
  end

  defp list(provider_id),
    do: wait(WorkbenchProviders.list_workbenches(Scope.system(), provider_id), @list_ms)

  defp destroy(provider_id, workbench_id),
    do:
      wait(
        WorkbenchProviders.destroy_workbench(Scope.system(), provider_id, workbench_id),
        @destroy_ms
      )

  defp wait({:ok, ref}, timeout) do
    receive do
      {^ref, reply} ->
        Process.demonitor(ref, [:flush])
        reply

      {:DOWN, ^ref, _, _, _} ->
        {:error, :not_connected}
    after
      timeout ->
        Process.demonitor(ref, [:flush])
        {:error, :no_answer}
    end
  end

  defp wait({:error, _reason} = error, _timeout), do: error
end
