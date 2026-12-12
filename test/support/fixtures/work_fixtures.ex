defmodule Matara.WorkFixtures do
  @moduledoc """
  Makes the Runner of a Work Item its Worker, as minting its token does, and
  returns the scope that Runner authenticates with. `stranger_scope/1` is the
  Runner of another Work Item, which is not the Worker. `record_run/1` has the
  Runtime record a Work Item's Run, as minting its token does.
  """

  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Repo
  alias Matara.Runtime.Views.CurrentRun
  alias Matara.Work
  alias Matara.Work.Ids
  alias Matara.Work.Views.WorkItem

  def worker_scope(work_item_id, station_id \\ nil),
    do: assign(runner_scope(work_item_id, station_id, work_item_id))

  def stranger_scope(work_item_id, station_id \\ nil),
    do: runner_scope(work_item_id, station_id, Ids.new_work_item_id())

  def work_item(work_item_id) do
    {:ok, item} = Work.find_work_item(to_string(work_item_id))
    item
  end

  def record_run(work_item_id, run \\ 1) do
    item = Repo.get!(WorkItem, work_item_id)

    Repo.insert!(%CurrentRun{id: item.id, work_order_id: item.work_order_id, run: run},
      on_conflict: :nothing
    )
  end

  defp assign(scope) do
    {:ok, worker} = Principal.dump(scope.principal)
    {:ok, _work_order} = Work.assign_worker(Scope.system(), scope.subject_id, worker)
    scope
  end

  defp runner_scope(work_item_id, station_id, runner_of) do
    %Scope{
      kind: :runner,
      subject_id: to_string(work_item_id),
      station_id: station_id,
      principal: %Principal{kind: "runner", id: to_string(runner_of)}
    }
  end
end
