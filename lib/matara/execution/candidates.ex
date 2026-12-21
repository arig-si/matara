defmodule Matara.Execution.Candidates do
  @moduledoc "What Execution reads about a Work Item before it places it."

  alias Matara.Access.Scope
  alias Matara.Execution.WorkerScope
  alias Matara.Revisions
  alias Matara.Revisions.Station
  alias Matara.Work
  alias Matara.WorkbenchProviders

  @running_states ~w(in_handoff in_work)

  defmodule Candidate do
    @moduledoc false
    @enforce_keys [:work_item_id, :item, :requires, :floor_id, :granted, :harness, :settings]
    defstruct @enforce_keys
  end

  def fetch(work_item_id) do
    with {:ok, item} <- fetch_item(work_item_id),
         :ok <- running(item),
         :ok <- unblocked(item),
         {:ok, station} <- fetch_station(item) do
      floor_id = Revisions.station_launch_details([item.station_id])[item.station_id].floor_id

      {:ok,
       %Candidate{
         work_item_id: work_item_id,
         item: item,
         requires: Station.required_labels(station),
         floor_id: floor_id,
         granted:
           WorkbenchProviders.list_granted_workbench_provider_ids(Scope.system(), floor_id),
         harness: Station.harness_name(station),
         settings: Station.harness_settings(station)
       }}
    end
  end

  defp fetch_item(work_item_id) do
    case Work.fetch_work_item(work_item_id) do
      {:ok, item} -> {:ok, item}
      {:error, :not_found} -> {:later, "the Work Item is not readable yet"}
    end
  end

  defp running(%{state: state}) when state in @running_states, do: :ok
  defp running(%{state: _state}), do: :unwanted

  defp unblocked(%{worker: nil}), do: :ok

  defp unblocked(%{id: id, worker: worker}) do
    if worker == WorkerScope.dumped_principal(id) do
      case Work.get_work_item!(WorkerScope.scope(id), to_string(id)) do
        %{blockers: []} -> :ok
        %{blockers: [_blocker | _rest]} -> :unwanted
      end
    else
      {:later, "the Work Item is not readable yet"}
    end
  end

  defp fetch_station(item) do
    case Revisions.fetch_runtime_station(Scope.system(), item.station_id) do
      {:ok, station} -> {:ok, station}
      {:error, :not_found} -> {:later, "the Station of the Work Item is not readable yet"}
    end
  end
end
