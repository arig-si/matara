defmodule Matara.WorkFixtures do
  @moduledoc """
  Makes the Runner of a Work Item its Worker, as minting its token does, and
  returns the scope that Runner authenticates with. `stranger_scope/1` is the
  Runner of another Work Item, which is not the Worker.
  """

  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Work
  alias Matara.Work.Ids

  def worker_scope(work_item_id, station_id \\ nil),
    do: assign(runner_scope(work_item_id, station_id, work_item_id))

  def stranger_scope(work_item_id, station_id \\ nil),
    do: runner_scope(work_item_id, station_id, Ids.new_work_item_id())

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
