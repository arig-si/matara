defmodule Matara.Execution.CandidatesTest do
  use Matara.DataCase, async: false

  import Matara.ExecutionFixtures, only: [work_item: 4]

  alias Matara.Execution.Candidates
  alias Matara.Execution.Candidates.Candidate
  alias Matara.Execution.WorkerScope
  alias Matara.WorkSubscribers

  test "a running Work Item with no Worker yet is a candidate" do
    id = work_item(nil, %{"gpu" => "nvidia"}, %{"model" => "m"}, [])

    assert {:ok,
            %Candidate{work_item_id: ^id, requires: %{"gpu" => "nvidia"}, harness: "claude-code"}} =
             Candidates.fetch(id)
  end

  test "a Work Item with an open Blocker is not wanted" do
    id = work_item(nil, %{}, %{}, [])
    :ok = WorkerScope.assign(id)
    WorkSubscribers.run(WorkSubscribers.all())
    assert {:ok, _candidate} = Candidates.fetch(id)

    :ok = WorkerScope.raise_blocker(id, "agent_failed", "boom")
    WorkSubscribers.run(WorkSubscribers.all())

    assert :unwanted = Candidates.fetch(id)
  end

  test "a Work Item that does not exist yet is asked about later" do
    assert {:later, "the Work Item is not readable yet"} =
             Candidates.fetch(to_string(Matara.Ids.new_work_item_id()))
  end
end
