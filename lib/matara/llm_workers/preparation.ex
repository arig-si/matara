defmodule Matara.LlmWorkers.Preparation do
  @moduledoc "Gives a Work Item an LLM Worker, and an LLM Worker a session."

  import Ecto.Query

  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Execution
  alias Matara.Floors
  alias Matara.LlmWorkers.LlmWorker
  alias Matara.LlmWorkers.Prompts
  alias Matara.LlmWorkers.WorkerScope
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Revisions.Station
  alias Matara.Timesheets
  alias Matara.Work

  def assign_llm_worker(work_item) do
    {:ok, _timesheet} = Timesheets.create_timesheet(Scope.system(), work_item)
    llm_worker = insert_llm_worker(work_item)
    {:ok, worker} = work_item.id |> WorkerScope.principal() |> Principal.dump()

    case Work.assign_worker(Scope.system(), work_item.id, worker) do
      {:ok, work_order, version} ->
        with :ok <- Work.await_work_items(work_order.id, version), do: {:ok, llm_worker}

      {:error, {:rule, _it_ended}} ->
        {:ended, llm_worker}
    end
  end

  defp insert_llm_worker(work_item) do
    Repo.insert!(
      %LlmWorker{
        work_item_id: work_item.id,
        work_order_id: work_item.work_order_id,
        session_id: Execution.new_session_id()
      },
      on_conflict: :nothing,
      conflict_target: :work_item_id
    )

    Repo.get_by!(LlmWorker, work_item_id: work_item.id)
  end

  def start_over(%LlmWorker{} = llm_worker) do
    blocked =
      from other in LlmWorker,
        where: other.id == ^llm_worker.id and other.state == :blocked,
        select: other

    changes = [
      state: :preparing,
      session_id: Execution.new_session_id(),
      session_version: 0,
      opening: nil,
      failed_turns: 0,
      failure_reason: nil,
      failure_detail: nil,
      updated_at: DateTime.utc_now()
    ]

    case Repo.update_all(blocked, set: changes) do
      {1, [llm_worker]} -> open_session(llm_worker)
      {0, []} -> :ok
    end
  end

  def open_session(%LlmWorker{work_item_id: work_item_id} = llm_worker) do
    scope = WorkerScope.scope(work_item_id)

    with {:ok, view} <- Work.fetch_worker_view(scope, work_item_id),
         {:ok, station} <- Revisions.fetch_station(scope, view.station.id) do
      station_id = view.station.id
      %{^station_id => launch} = Revisions.station_launch_details([station_id])
      floor_id = launch.floor_id
      %{^floor_id => floor_name} = Floors.floor_names([floor_id])

      Execution.open_session(%{
        id: llm_worker.session_id,
        floor_id: floor_id,
        principal: WorkerScope.principal(work_item_id),
        harness: Station.harness_name(station),
        settings: Station.harness_settings(station),
        requires: Station.required_labels(station),
        instructions: Prompts.system(view),
        setup: launch.setup,
        env: %{
          "MATARA_WORK_ITEM_ID" => to_string(work_item_id),
          "MATARA_FLOOR" => floor_name,
          "MATARA_REVISION" => Integer.to_string(launch.revision_number),
          "MATARA_STATION" => launch.name
        },
        extensions: launch.extensions,
        context: %{
          "workItemId" => to_string(work_item_id),
          "workOrderId" => to_string(llm_worker.work_order_id),
          "floor" => %{"id" => to_string(floor_id), "name" => floor_name},
          "revision" => %{
            "id" => to_string(launch.revision_id),
            "number" => launch.revision_number
          },
          "station" => launch.name
        }
      })
    end
  end
end
