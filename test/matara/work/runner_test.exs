defmodule Matara.Work.RunnerTest do
  use ExUnit.Case, async: true

  alias Matara.Work.Events.RunnerBlocked
  alias Matara.Work.Events.RunnerCrashesCounted
  alias Matara.Work.Events.RunnerNotResponding
  alias Matara.Work.Events.RunnerRunDecided
  alias Matara.Work.Events.RunnerSilencesForgotten
  alias Matara.Work.Events.RunnerUnblocked
  alias Matara.Work.Ids
  alias Matara.Work.Runner

  @silence 60_000
  @start ~U[2026-12-07 10:00:00.000000Z]

  setup do
    %{runner: %Runner{work_item_id: Ids.new_work_item_id()}}
  end

  defp rebuild(runner, events), do: Enum.reduce(events, runner, &Runner.apply_event(&2, &1))

  defp act!(runner, command, params) do
    {:ok, events} = apply(Runner, command, [runner, params])
    rebuild(runner, events)
  end

  defp at(seconds), do: DateTime.shift(@start, second: seconds)

  defp actual(params) do
    Map.merge(
      %{value: "running", crashes: 0, reason: nil, run: 0, work_item_state: "in_work"},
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
        work_item_state: "in_work"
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
        wanted_running: true,
        silent_after_ms: @silence,
        work_item_state: "in_work",
        at: at(61)
      },
      params
    )
  end

  defp unblock(runner, at \\ at(30)), do: %{blocker_id: runner.blocker.id, at: at}

  defp blocked(runner, reason) do
    rebuild(runner, [
      %RunnerBlocked{
        work_item_id: runner.work_item_id,
        blocker_id: Ids.new_blocker_id(),
        reason: reason,
        detail: "blocked",
        run: 0
      }
    ])
  end

  defp silent(runner, silences) do
    rebuild(runner, [
      %RunnerNotResponding{work_item_id: runner.work_item_id, run: 0, silences: silences},
      %RunnerRunDecided{work_item_id: runner.work_item_id, run: 1, cause: :not_responding}
    ])
  end

  test "a session that gave up after the last retry blocks the Runner", %{runner: runner} do
    runner = blocked(runner, :crashes)
    runner = act!(runner, :unblock, unblock(runner))

    assert {:ok, []} = Runner.report_session(runner, session(%{since: at(10)}))

    assert {:ok, [%RunnerBlocked{reason: :gave_up, detail: "out of ideas"}]} =
             Runner.report_session(runner, session(%{since: at(40)}))
  end

  test "an incompatible image blocks the Runner", %{runner: runner} do
    assert {:ok, [%RunnerBlocked{reason: :image_incompatible, detail: "no arm64", run: 2}]} =
             Runner.report_actual(
               runner,
               actual(%{value: "image_incompatible", reason: "no arm64", run: 2})
             )
  end

  test "a report of an incompatible image of an earlier Run is refused", %{runner: runner} do
    runner = rebuild(runner, [%RunnerRunDecided{work_item_id: runner.work_item_id, run: 3}])

    assert {:error, :conflict} =
             Runner.report_actual(runner, actual(%{value: "image_incompatible", run: 2}))
  end

  test "a changed crash count is counted", %{runner: runner} do
    assert {:ok, [%RunnerCrashesCounted{crashes: 2, run: 1}]} =
             Runner.report_actual(runner, actual(%{value: "crashed", crashes: 2, run: 1}))

    runner = act!(runner, :report_actual, actual(%{crashes: 2}))
    assert {:ok, []} = Runner.report_actual(runner, actual(%{crashes: 2}))
  end

  test "three crashes in a row since it was last unblocked block the Runner", %{runner: runner} do
    runner =
      runner
      |> act!(:report_actual, actual(%{crashes: 2}))
      |> blocked(:gave_up)
      |> then(&act!(&1, :unblock, unblock(&1)))

    assert {:ok, [%RunnerCrashesCounted{crashes: 4}]} =
             Runner.report_actual(runner, actual(%{value: "crashed", crashes: 4}))

    assert {:ok,
            [
              %RunnerCrashesCounted{crashes: 5},
              %RunnerBlocked{reason: :crashes, detail: "crashed 3 times in a row: OOM"}
            ]} =
             Runner.report_actual(
               runner,
               actual(%{value: "crashed", crashes: 5, reason: "OOM"})
             )
  end

  test "clearing its Blocker unblocks the Runner", %{runner: runner} do
    runner = runner |> silent(3) |> blocked(:not_responding)
    blocker_id = runner.blocker.id

    assert {:ok, [%RunnerUnblocked{blocker_id: ^blocker_id} = unblocked]} =
             Runner.unblock(runner, unblock(runner))

    assert %Runner{blocker: nil, silences: 0, unblocked_at: at} = rebuild(runner, [unblocked])
    assert at == at(30)
  end

  test "a cleared Blocker that is not its own leaves the Runner as it is", %{runner: runner} do
    assert {:ok, []} = Runner.unblock(runner, %{blocker_id: Ids.new_blocker_id(), at: at(30)})

    runner = blocked(runner, :gave_up)
    assert {:ok, []} = Runner.unblock(runner, %{blocker_id: Ids.new_blocker_id(), at: at(30)})
  end

  test "unblocking after an incompatible image starts a new Run", %{runner: runner} do
    runner =
      act!(runner, :report_actual, actual(%{value: "image_incompatible", reason: "x", run: 4}))

    assert {:ok, [%RunnerUnblocked{}, %RunnerRunDecided{run: 5, cause: :retried}]} =
             Runner.unblock(runner, unblock(runner))
  end

  test "a Run silent for too long is found not responding", %{runner: runner} do
    assert {:ok, []} = Runner.watch(runner, watch(%{heard_at: at(30)}))
    assert {:ok, []} = Runner.watch(runner, watch(%{wanted_running: false}))

    assert {:ok, [%RunnerNotResponding{run: 0, silences: 1, heard_at: nil} | _]} =
             Runner.watch(runner, watch(%{}))
  end

  test "a Run found not responding is followed by a new Run", %{runner: runner} do
    assert {:ok,
            [%RunnerNotResponding{run: 2}, %RunnerRunDecided{run: 3, cause: :not_responding}]} =
             Runner.watch(runner, watch(%{run: 2}))
  end

  test "three findings in a row block the Runner", %{runner: runner} do
    runner = silent(runner, 2)

    assert {:ok,
            [
              %RunnerNotResponding{silences: 3},
              %RunnerRunDecided{run: 2},
              %RunnerBlocked{reason: :not_responding, detail: detail}
            ]} = Runner.watch(runner, watch(%{run: 1}))

    assert detail == "the runner did not respond 3 times in a row, each time for 60 s or more"
  end

  test "findings are forgotten after a Run heard for ten silences", %{runner: runner} do
    runner = silent(runner, 2)

    assert {:ok, []} = Runner.watch(runner, watch(%{run: 1, at: at(599), heard_at: at(590)}))

    assert {:ok, [%RunnerSilencesForgotten{run: 1}]} =
             Runner.watch(runner, watch(%{run: 1, at: at(600), heard_at: at(590)}))
  end

  test "the Runner of an ended Work Item is not blocked", %{runner: runner} do
    assert {:ok, []} =
             Runner.report_actual(
               runner,
               actual(%{
                 value: "image_incompatible",
                 reason: "x",
                 run: 1,
                 work_item_state: "accepted"
               })
             )
  end

  test "a blocked Runner is not blocked again", %{runner: runner} do
    assert {:ok, []} = runner |> blocked(:crashes) |> Runner.report_session(session(%{}))
  end
end
