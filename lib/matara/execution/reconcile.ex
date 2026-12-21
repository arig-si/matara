defmodule Matara.Execution.Reconcile do
  @moduledoc "Makes what a Workbench Provider holds agree with what Execution records, deciding with the records and workers of the moment it destroys."

  alias Matara.Access.Scope
  alias Matara.Execution.Candidates
  alias Matara.Execution.Options
  alias Matara.Execution.Workbenches
  alias Matara.WorkbenchProviders

  def run(%Options{} = options, provider_id) do
    with {:ok, listed} <- WorkbenchProviders.list_workbenches(Scope.system(), provider_id) do
      for workbench <- listed,
          not recorded?(workbench.id, provider_id),
          do: WorkbenchProviders.destroy_workbench(Scope.system(), provider_id, workbench.id)
    end

    for row <- Workbenches.list_for_provider(provider_id), idle?(options, row) do
      with :ok <-
             WorkbenchProviders.destroy_workbench(Scope.system(), provider_id, to_string(row.id)),
           do: Workbenches.delete(row.id)
    end

    :ok
  end

  defp recorded?(workbench_id, provider_id),
    do: Enum.any?(Workbenches.list_for_provider(provider_id), &(to_string(&1.id) == workbench_id))

  defp idle?(options, row) do
    work_item_id = to_string(row.work_item_id)

    Registry.lookup(options.registry, work_item_id) == [] and
      Candidates.fetch(work_item_id) == :unwanted
  end
end
