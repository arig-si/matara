defmodule Matara.Timesheets do
  @moduledoc "Keeps when the agent of each Work Item worked and when it waited for a Workbench."
  @behaviour Bodyguard.Policy

  import Ecto.Query

  alias Matara.Access.Scope
  alias Matara.Repo
  alias Matara.Timesheets.Events
  alias Matara.Timesheets.Lines
  alias Matara.Timesheets.Timesheet
  alias Matara.Work.Views.WorkItem
  alias Matara.Work.Views.WorkOrder

  @impl true
  def authorize(:read_timesheets, %Scope{kind: kind}, _params), do: kind in [:user, :system]
  def authorize(:write_timesheets, %Scope{kind: :system}, _params), do: true
  def authorize(_action, _scope, _params), do: false

  def list_timesheets(scope, %WorkOrder{} = work_order) do
    with :ok <- Bodyguard.permit(__MODULE__, :read_timesheets, scope) do
      {:ok, Repo.all(from Timesheet, where: [work_order_id: ^work_order.id], order_by: :id)}
    end
  end

  def subscribe_timesheets(scope, %WorkOrder{} = work_order) do
    with :ok <- Bodyguard.permit(__MODULE__, :read_timesheets, scope),
         do: Events.subscribe(work_order)
  end

  def fetch_timesheet(scope, work_item_id) do
    with :ok <- Bodyguard.permit(__MODULE__, :read_timesheets, scope) do
      case Repo.get_by(Timesheet, work_item_id: work_item_id) do
        nil -> {:error, :not_found}
        timesheet -> {:ok, timesheet}
      end
    end
  end

  def create_timesheet(scope, %WorkItem{} = work_item) do
    with :ok <- Bodyguard.permit(__MODULE__, :write_timesheets, scope) do
      Repo.insert(
        %Timesheet{work_order_id: work_item.work_order_id, work_item_id: work_item.id},
        conflict_target: :work_item_id,
        on_conflict: {:replace, [:work_item_id]},
        returning: true
      )
    end
  end

  def preload(timesheets), do: Repo.preload(timesheets, :lines)

  def turn_started(scope, %Timesheet{} = timesheet, at) do
    with :ok <- Bodyguard.permit(__MODULE__, :write_timesheets, scope),
         do: Lines.create_line(timesheet, %{kind: :turn, started_at: at})
  end

  def turn_ended(scope, %Timesheet{} = timesheet, at) do
    with :ok <- Bodyguard.permit(__MODULE__, :write_timesheets, scope),
         do: Lines.end_line(timesheet, :turn, at)
  end

  def workbench_wait_started(scope, %Timesheet{} = timesheet, reason, at) do
    with :ok <- Bodyguard.permit(__MODULE__, :write_timesheets, scope),
         do:
           Lines.create_line(timesheet, %{kind: :workbench_wait, reason: reason, started_at: at})
  end

  def workbench_wait_ended(scope, %Timesheet{} = timesheet, at) do
    with :ok <- Bodyguard.permit(__MODULE__, :write_timesheets, scope),
         do: Lines.end_line(timesheet, :workbench_wait, at)
  end
end
