defmodule Matara.Timesheets do
  @moduledoc "Keeps when the agent of each Work Item worked and when it waited for a Workbench."
  @behaviour Bodyguard.Policy

  alias Matara.Access.Scope
  alias Matara.Timesheets.Events
  alias Matara.Timesheets.Lines

  @impl true
  def authorize(:read_timesheets, %Scope{kind: :user}, _params), do: true
  def authorize(:write_timesheets, %Scope{kind: :system}, _params), do: true
  def authorize(_action, _scope, _params), do: false

  def list_timesheets(scope, work_item_ids) do
    with :ok <- Bodyguard.permit(__MODULE__, :read_timesheets, scope),
         do: {:ok, Lines.list_timesheets(work_item_ids)}
  end

  def subscribe_timesheets(scope, work_item_ids) do
    with :ok <- Bodyguard.permit(__MODULE__, :read_timesheets, scope),
         do: Enum.each(work_item_ids, &Events.subscribe/1)
  end

  def turn_started(scope, work_item_id, at) do
    with :ok <- Bodyguard.permit(__MODULE__, :write_timesheets, scope),
         do: Lines.start(work_item_id, %{kind: :turn, started_at: at})
  end

  def turn_ended(scope, work_item_id, at) do
    with :ok <- Bodyguard.permit(__MODULE__, :write_timesheets, scope),
         do: Lines.finish(work_item_id, :turn, at)
  end

  def workbench_wait_started(scope, work_item_id, reason, at) do
    with :ok <- Bodyguard.permit(__MODULE__, :write_timesheets, scope),
         do: Lines.start(work_item_id, %{kind: :workbench_wait, reason: reason, started_at: at})
  end

  def workbench_wait_ended(scope, work_item_id, at) do
    with :ok <- Bodyguard.permit(__MODULE__, :write_timesheets, scope),
         do: Lines.finish(work_item_id, :workbench_wait, at)
  end
end
