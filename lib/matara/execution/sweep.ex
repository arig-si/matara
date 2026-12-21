defmodule Matara.Execution.Sweep do
  @moduledoc "Lists the Work Items that are running now."

  alias Matara.Access.Scope
  alias Matara.Floors
  alias Matara.Work

  @running_states ~w(in_handoff in_work)

  def running_work_item_ids do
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
    with {:ok, page} <- Work.list_work_item_states_on_floor(floor_id, [], page_params(after_id)) do
      acc =
        Enum.reduce(page.data, acc, fn row, acc ->
          if row.state in @running_states, do: [to_string(row.id) | acc], else: acc
        end)

      if page.next_after, do: running_on(floor_id, page.next_after, acc), else: {:ok, acc}
    end
  end

  defp page_params(nil), do: %{"limit" => 100}
  defp page_params(after_id), do: %{"limit" => 100, "after" => to_string(after_id)}
end
