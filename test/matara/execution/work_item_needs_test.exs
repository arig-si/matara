defmodule Matara.Execution.WorkItemNeedsTest do
  use Matara.DataCase, async: true

  import Matara.ExecutionFixtures, only: [work_item: 4]

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Execution.WorkerScope
  alias Matara.Execution.WorkItemNeeds
  alias Matara.Execution.WorkItemNeeds.Need
  alias Matara.WorkFixtures
  alias Matara.WorkSubscribers

  test "a running Work Item with no Worker yet is a need" do
    id = work_item(nil, %{"gpu" => "nvidia"}, %{"model" => "m"}, [])

    assert {:ok, %Need{work_item_id: ^id, requires: %{"gpu" => "nvidia"}, harness: "claude-code"}} =
             WorkItemNeeds.fetch(id)
  end

  test "a Work Item with an open Blocker is not wanted" do
    id = work_item(nil, %{}, %{}, [])
    :ok = WorkerScope.assign(id)
    WorkSubscribers.run(WorkSubscribers.all())
    assert {:ok, _candidate} = WorkItemNeeds.fetch(id)

    :ok = WorkerScope.raise_blocker(id, "agent_failed", "boom")
    WorkSubscribers.run(WorkSubscribers.all())

    assert :unwanted = WorkItemNeeds.fetch(id)
  end

  test "a Work Item in review still holds its Workbench, an accepted one does not" do
    id = work_item(nil, %{}, %{}, [])
    worker = WorkFixtures.worker_scope(id)
    {:ok, _, _} = WorkFixtures.commit_work_item(worker, id, %{"understanding" => "Do it."})
    {:ok, _, _} = WorkFixtures.return_work_item(worker, id, %{"result" => "Done."})
    WorkSubscribers.run(WorkSubscribers.all())

    assert {:ok, %Need{}} = WorkItemNeeds.fetch(id)

    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    WorkFixtures.accept_work_item(member, id, %{})
    WorkSubscribers.run(WorkSubscribers.all())

    assert :unwanted = WorkItemNeeds.fetch(id)
  end

  test "a Work Item that does not exist yet is asked about later" do
    assert {:later, "the Work Item is not readable yet"} =
             WorkItemNeeds.fetch(to_string(Matara.Ids.new_work_item_id()))
  end
end
