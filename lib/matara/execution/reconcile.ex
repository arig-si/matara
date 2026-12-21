defmodule Matara.Execution.Reconcile do
  @moduledoc "Makes what a Workbench Provider holds agree with what Execution records, deciding with the records and workers of the moment it destroys."

  alias Matara.Access.Scope
  alias Matara.Execution.Candidates
  alias Matara.Execution.Options
  alias Matara.Execution.Telemetry
  alias Matara.Execution.Workbenches
  alias Matara.WorkbenchProviders

  @list_ms to_timeout(second: 30)
  @destroy_ms to_timeout(minute: 2)

  def run(%Options{} = options, provider_id) do
    with {:ok, listed} <- list(provider_id) do
      for workbench <- listed, not recorded?(workbench.id, provider_id) do
        destroy(provider_id, workbench.id)
        announce(options, workbench.id)
      end
    end

    for row <- Workbenches.list_for_provider(provider_id), idle?(options, row) do
      with :ok <- destroy(provider_id, to_string(row.id)) do
        Workbenches.delete(row.id)
        announce(options, to_string(row.id))
      end
    end

    :ok
  end

  defp list(provider_id),
    do: wait(WorkbenchProviders.list_workbenches(Scope.system(), provider_id), @list_ms)

  defp destroy(provider_id, workbench_id),
    do:
      wait(
        WorkbenchProviders.destroy_workbench(Scope.system(), provider_id, workbench_id),
        @destroy_ms
      )

  defp announce(options, workbench_id),
    do: Telemetry.dispatcher(options, :workbench_destroyed, %{workbench_id: workbench_id})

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

  defp recorded?(workbench_id, provider_id),
    do: Enum.any?(Workbenches.list_for_provider(provider_id), &(to_string(&1.id) == workbench_id))

  defp idle?(options, row) do
    work_item_id = to_string(row.work_item_id)

    Registry.lookup(options.registry, work_item_id) == [] and
      Candidates.fetch(work_item_id) == :unwanted
  end
end
