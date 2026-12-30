defmodule Matara.Execution.WorkItemResync do
  @moduledoc "Lists the Work Items the Dispatcher looks at: those not accepted and not cancelled, and those with a recorded Workbench."

  alias Matara.Access.Scope
  alias Matara.Execution.Workbenches
  alias Matara.Floors
  alias Matara.Work

  def work_item_ids do
    with {:ok, running} <- running_work_item_ids() do
      recorded = Enum.map(Workbenches.list(), &to_string(&1.work_item_id))
      {:ok, Enum.uniq(running ++ recorded)}
    end
  end

  defp running_work_item_ids do
    with {:ok, floor_ids} <- floor_ids(nil, []) do
      Enum.reduce_while(floor_ids, {:ok, []}, fn floor_id, {:ok, acc} ->
        case running_on(floor_id, nil, acc) do
          {:ok, acc} -> {:cont, {:ok, acc}}
          {:error, _reason} = error -> {:halt, error}
        end
      end)
    end
  end

  defp floor_ids(after_id, acc) do
    with {:ok, page} <- Floors.list_all_floors(Scope.system(), page_params(after_id)) do
      acc = Enum.reduce(page.data, acc, &[&1.id | &2])
      if page.next_after, do: floor_ids(page.next_after, acc), else: {:ok, acc}
    end
  end

  defp running_on(floor_id, after_id, acc) do
    with {:ok, page} <- Work.list_work_item_states_on_floor(floor_id, page_params(after_id)) do
      acc =
        Enum.reduce(page.data, acc, fn row, acc ->
          if Work.work_item_ended?(row), do: acc, else: [to_string(row.id) | acc]
        end)

      if page.next_after, do: running_on(floor_id, page.next_after, acc), else: {:ok, acc}
    end
  end

  defp page_params(nil), do: %{"limit" => 100}
  defp page_params(after_id), do: %{"limit" => 100, "after" => to_string(after_id)}
end
