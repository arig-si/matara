defmodule Matara.Execution.Setup do
  @moduledoc "The steps of Setup, what happens to a new Workbench before its agent starts."

  alias Matara.Floors
  alias Matara.Revisions
  alias Matara.Work
  alias Matara.WorkbenchProviders.Command

  @script_timeout_ms to_timeout(hour: 1)

  defmodule Step do
    @moduledoc false
    @enforce_keys [:name, :command]
    defstruct [:name, :command]
  end

  def steps(work_item_id) do
    with {:ok, item} <- Work.fetch_work_item(work_item_id),
         %{} = station <- Revisions.station_launch_details([item.station_id])[item.station_id],
         {:ok, floor_name} <-
           Map.fetch(Floors.floor_names([station.floor_id]), station.floor_id) do
      {:ok, station_script(work_item_id, floor_name, station)}
    else
      _unreadable -> {:error, :not_found}
    end
  end

  defp station_script(_work_item_id, _floor_name, %{setup: script}) when script in [nil, ""],
    do: []

  defp station_script(work_item_id, floor_name, station) do
    [
      %Step{
        name: "the Station's setup script",
        command: %Command{
          command: ["sh", "-s"],
          stdin: station.setup,
          env: %{
            "MATARA_WORK_ITEM_ID" => work_item_id,
            "MATARA_FLOOR" => floor_name,
            "MATARA_REVISION" => Integer.to_string(station.revision_number),
            "MATARA_STATION" => station.name
          },
          timeout_ms: @script_timeout_ms
        }
      }
    ]
  end
end
