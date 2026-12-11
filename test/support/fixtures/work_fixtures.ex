defmodule Matara.WorkFixtures do
  @moduledoc """
  Makes a runner of a Run the Worker of a Work Item, as minting its token does,
  and returns the scope that runner authenticates with. `stranger_scope/1`
  is a runner that was never assigned, such as the runner of a replaced Run.
  """

  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Work

  def worker_scope(work_item_id, station_id \\ nil, run \\ 1) do
    scope = stranger_scope(work_item_id, station_id, run)
    {:ok, worker} = Principal.dump(scope.principal)
    {:ok, _work_order} = Work.assign_worker(Scope.system(), scope.subject_id, worker)
    scope
  end

  def stranger_scope(work_item_id, station_id \\ nil, run \\ 1) do
    id = to_string(work_item_id)

    %Scope{
      kind: :runner,
      subject_id: id,
      station_id: station_id,
      run: run,
      principal: %Principal{kind: "runner", id: "#{id}/#{run}"}
    }
  end
end
