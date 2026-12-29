defmodule Matara.Execution.WorkItemNeeds do
  @moduledoc "What Execution reads about a Work Item before it places it."

  alias Matara.Access.Scope
  alias Matara.Execution.Timekeeping
  alias Matara.Revisions
  alias Matara.Revisions.Station
  alias Matara.Work
  alias Matara.WorkbenchProviders

  defmodule Need do
    @moduledoc false
    @enforce_keys [
      :work_item_id,
      :item,
      :timesheet,
      :requires,
      :floor_id,
      :granted,
      :harness,
      :settings,
      :inference
    ]
    defstruct @enforce_keys
  end

  def fetch(work_item_id) do
    with {:ok, item} <- Work.fetch_work_item(work_item_id),
         :ok <- running(item),
         :ok <- unblocked(item),
         {:ok, station} <- Revisions.fetch_station(Scope.system(), item.station_id),
         {:ok, timesheet} <- Timekeeping.fetch_or_create_timesheet(item) do
      {inference, settings} = station |> Station.harness_settings() |> Map.pop("inference")
      floor_id = Revisions.station_launch_details([item.station_id])[item.station_id].floor_id

      {:ok,
       %Need{
         work_item_id: work_item_id,
         item: item,
         timesheet: timesheet,
         requires: Station.required_labels(station),
         floor_id: floor_id,
         granted:
           WorkbenchProviders.list_granted_workbench_provider_ids(Scope.system(), floor_id),
         harness: Station.harness_name(station),
         settings: settings,
         inference: inference
       }}
    else
      {:error, :not_found} -> :unwanted
      :unwanted -> :unwanted
    end
  end

  defp running(item), do: if(Work.work_item_ended?(item), do: :unwanted, else: :ok)

  defp unblocked(item), do: if(Work.work_item_blocked?(item.id), do: :unwanted, else: :ok)
end
