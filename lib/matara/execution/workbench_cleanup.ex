defmodule Matara.Execution.WorkbenchCleanup do
  @moduledoc "Destroys the Workbenches a Workbench Provider holds and Execution has no record of, deciding with the records of the moment it destroys."

  alias Matara.Access.Scope
  alias Matara.Execution.Telemetry
  alias Matara.Execution.Workbenches
  alias Matara.WorkbenchProviders

  @list_ms to_timeout(second: 30)
  @destroy_ms to_timeout(minute: 2)

  def run(provider_id) do
    Telemetry.span(%{provider_id: provider_id}, [:workbench_cleanup], fn ->
      {:ok, %{destroyed: destroy_strays(provider_id)}}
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
