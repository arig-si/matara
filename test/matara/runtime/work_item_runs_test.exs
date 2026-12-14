defmodule Matara.Runtime.WorkItemRunsTest do
  use ExUnit.Case, async: true

  alias Matara.Runtime.Events.CrashesCounted
  alias Matara.Runtime.Events.NotResponding
  alias Matara.Runtime.Events.NotRespondingForgotten
  alias Matara.Runtime.Events.RunDecided
  alias Matara.Runtime.Events.RunsBlocked
  alias Matara.Runtime.Events.RunsUnblocked
  alias Matara.Runtime.WorkItemRuns
  alias Matara.Work.Ids

  @timeout 60_000
  @start ~U[2026-12-07 10:00:00.000000Z]

  setup do
    %{runner: %WorkItemRuns{work_item_id: Ids.new_work_item_id()}}
  end

  defp rebuild(runner, events), do: Enum.reduce(events, runner, &WorkItemRuns.apply_event(&2, &1))

  defp act!(runner, command, params) do
    {:ok, events} = apply(WorkItemRuns, command, [runner, params])
    rebuild(runner, events)
  end

  defp at(seconds), do: DateTime.shift(@start, second: seconds)

  defp actual(params) do
    Map.merge(
      %{value: "running", crashes: 0, reason: nil, run: 0, stopped: false},
      params
    )
  end

  defp session(params) do
    Map.merge(
      %{
        status: "gave_up",
        reason: "out of ideas",
        since: at(0),
        run: 0,
        stopped: false
      },
      params
    )
  end

  defp watch(params) do
    Map.merge(
      %{
        run: 0,
        running_since: at(0),
        heard_at: nil,
        desired_running: true,
        not_responding_after_ms: @timeout,
        stopped: false,
        at: at(61)
      },
      params
    )
  end

  defp unblock(runner, at \\ at(30)), do: %{blocker_id: runner.blocker.id, at: at}

  defp blocked(runner, reason) do
    rebuild(runner, [
      %RunsBlocked{
        work_item_id: runner.work_item_id,
        blocker_id: Ids.new_blocker_id(),
        reason: reason,
        detail: "blocked",
        run: 0
      }
    ])
  end

  defp not_responding(runner, not_responding_count) do
    rebuild(runner, [
      %NotResponding{
        work_item_id: runner.work_item_id,
        run: 0,
        not_responding_count: not_responding_count
      },
      %RunDecided{work_item_id: runner.work_item_id, run: 1, cause: :not_responding}
    ])
  end

  test "a session that gave up after the last retry blocks the Runner", %{runner: runner} do
    runner = blocked(runner, :crashes)
    runner = act!(runner, :unblock, unblock(runner))

    assert {:ok, []} = WorkItemRuns.report_session(runner, session(%{since: at(10)}))

    assert {:ok, [%RunsBlocked{reason: :gave_up, detail: "out of ideas"}]} =
             WorkItemRuns.report_session(runner, session(%{since: at(40)}))
  end

  test "an incompatible image blocks the Runner", %{runner: runner} do
    assert {:ok, [%RunsBlocked{reason: :image_incompatible, detail: "no arm64", run: 2}]} =
             WorkItemRuns.report_state(
               runner,
               actual(%{value: "image_incompatible", reason: "no arm64", run: 2})
             )
  end

  test "a report of an incompatible image of an earlier Run is refused", %{runner: runner} do
    runner = rebuild(runner, [%RunDecided{work_item_id: runner.work_item_id, run: 3}])

    assert {:error, :conflict} =
             WorkItemRuns.report_state(runner, actual(%{value: "image_incompatible", run: 2}))
  end

  test "a changed crash count is counted", %{runner: runner} do
    assert {:ok, [%CrashesCounted{crashes: 2, run: 1}]} =
             WorkItemRuns.report_state(runner, actual(%{value: "crashed", crashes: 2, run: 1}))

    runner = act!(runner, :report_state, actual(%{crashes: 2}))
    assert {:ok, []} = WorkItemRuns.report_state(runner, actual(%{crashes: 2}))
  end

  test "three crashes in a row since it was last unblocked block the Runner", %{runner: runner} do
    runner =
      runner
      |> act!(:report_state, actual(%{crashes: 2}))
      |> blocked(:gave_up)
      |> then(&act!(&1, :unblock, unblock(&1)))

    assert {:ok, [%CrashesCounted{crashes: 4}]} =
             WorkItemRuns.report_state(runner, actual(%{value: "crashed", crashes: 4}))

    assert {:ok,
            [
              %CrashesCounted{crashes: 5},
              %RunsBlocked{reason: :crashes, detail: "crashed 3 times in a row: OOM"}
            ]} =
             WorkItemRuns.report_state(
               runner,
               actual(%{value: "crashed", crashes: 5, reason: "OOM"})
             )
  end

  test "clearing its Blocker unblocks the Runner", %{runner: runner} do
    runner = runner |> not_responding(3) |> blocked(:not_responding)
    blocker_id = runner.blocker.id

    assert {:ok,
            [
              %RunsUnblocked{blocker_id: ^blocker_id},
              %RunDecided{run: 2, cause: :retried}
            ] = events} = WorkItemRuns.unblock(runner, unblock(runner))

    assert %WorkItemRuns{blocker: nil, not_responding_count: 0, run: 2, unblocked_at: at} =
             rebuild(runner, events)

    assert at == at(30)
  end

  test "a cleared Blocker that is not its own leaves the Runner as it is", %{runner: runner} do
    assert {:ok, []} =
             WorkItemRuns.unblock(runner, %{blocker_id: Ids.new_blocker_id(), at: at(30)})

    runner = blocked(runner, :gave_up)

    assert {:ok, []} =
             WorkItemRuns.unblock(runner, %{blocker_id: Ids.new_blocker_id(), at: at(30)})
  end

  test "unblocking starts a new Run whatever the reason", %{runner: runner} do
    for reason <- [:gave_up, :crashes, :not_responding, :image_incompatible] do
      runner = blocked(runner, reason)

      assert {:ok, [%RunsUnblocked{}, %RunDecided{run: 1, cause: :retried}]} =
               WorkItemRuns.unblock(runner, unblock(runner))
    end
  end

  test "the new Run follows the Run that was blocked", %{runner: runner} do
    runner =
      act!(runner, :report_state, actual(%{value: "image_incompatible", reason: "x", run: 4}))

    assert {:ok, [%RunsUnblocked{}, %RunDecided{run: 5, cause: :retried}]} =
             WorkItemRuns.unblock(runner, unblock(runner))
  end

  test "the new Run follows a Run decided after the blocked one", %{runner: runner} do
    runner = runner |> not_responding(1) |> blocked(:crashes)

    assert {:ok, [%RunsUnblocked{}, %RunDecided{run: 2}]} =
             WorkItemRuns.unblock(runner, unblock(runner))
  end

  test "a Run not heard for too long is found not responding", %{runner: runner} do
    assert {:ok, []} = WorkItemRuns.watch(runner, watch(%{heard_at: at(30)}))
    assert {:ok, []} = WorkItemRuns.watch(runner, watch(%{desired_running: false}))

    assert {:ok, [%NotResponding{run: 0, not_responding_count: 1, heard_at: nil} | _]} =
             WorkItemRuns.watch(runner, watch(%{}))
  end

  test "a Run found not responding is followed by a new Run", %{runner: runner} do
    assert {:ok, [%NotResponding{run: 2}, %RunDecided{run: 3, cause: :not_responding}]} =
             WorkItemRuns.watch(runner, watch(%{run: 2}))
  end

  test "three findings in a row block the Runner", %{runner: runner} do
    runner = not_responding(runner, 2)

    assert {:ok,
            [
              %NotResponding{not_responding_count: 3},
              %RunDecided{run: 2},
              %RunsBlocked{reason: :not_responding, detail: detail}
            ]} = WorkItemRuns.watch(runner, watch(%{run: 1}))

    assert detail == "the runner did not respond 3 times in a row, each time for 60 s or more"
  end

  test "findings are forgotten after a Run heard for ten not_responding_count", %{runner: runner} do
    runner = not_responding(runner, 2)

    assert {:ok, []} =
             WorkItemRuns.watch(runner, watch(%{run: 1, at: at(599), heard_at: at(590)}))

    assert {:ok, [%NotRespondingForgotten{run: 1}]} =
             WorkItemRuns.watch(runner, watch(%{run: 1, at: at(600), heard_at: at(590)}))
  end

  test "the Runner of an ended Work Item is not blocked", %{runner: runner} do
    assert {:ok, []} =
             WorkItemRuns.report_state(
               runner,
               actual(%{
                 value: "image_incompatible",
                 reason: "x",
                 run: 1,
                 stopped: true
               })
             )
  end

  test "a blocked Runner is not blocked again", %{runner: runner} do
    assert {:ok, []} = runner |> blocked(:crashes) |> WorkItemRuns.report_session(session(%{}))
  end
end
