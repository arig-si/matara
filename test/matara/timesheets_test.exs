defmodule Matara.TimesheetsTest do
  use Matara.DataCase, async: true

  alias Ecto.Adapters.SQL.Sandbox
  alias Matara.Access.Scope
  alias Matara.Ids
  alias Matara.Timesheets
  alias Matara.Timesheets.Line
  alias Matara.Timesheets.Timesheet
  alias Matara.Work.Views.WorkItem
  alias Matara.Work.Views.WorkOrder

  @system Scope.system()
  @user %Scope{kind: :user, role: :member}

  @t1 ~U[2026-12-24 10:00:00.000000Z]
  @t2 ~U[2026-12-24 10:01:00.000000Z]
  @t3 ~U[2026-12-24 10:02:00.000000Z]

  setup do
    order = %WorkOrder{id: Ids.new_work_order_id()}
    %{order: order, timesheet: timesheet(order)}
  end

  defp timesheet(order) do
    {:ok, timesheet} = Timesheets.create_timesheet(@system, item(order))
    timesheet
  end

  defp item(order), do: %WorkItem{id: Ids.new_work_item_id(), work_order_id: order.id}

  defp lines(timesheet) do
    for line <- Timesheets.preload(timesheet).lines,
        do: {line.kind, line.started_at, line.ended_at, line.reason}
  end

  test "a Turn is open until it ends", %{order: order, timesheet: timesheet} do
    assert :ok = Timesheets.turn_started(@system, timesheet, @t1)
    assert lines(timesheet) == [{:turn, @t1, nil, nil}]

    assert :ok = Timesheets.turn_ended(@system, timesheet, @t2)
    assert :ok = Timesheets.turn_ended(@system, timesheet, @t3)
    assert lines(timesheet) == [{:turn, @t1, @t2, nil}]
  end

  test "a Turn that starts ends the one still open", %{order: order, timesheet: timesheet} do
    :ok = Timesheets.turn_started(@system, timesheet, @t1)
    :ok = Timesheets.turn_started(@system, timesheet, @t2)
    assert lines(timesheet) == [{:turn, @t1, @t2, nil}, {:turn, @t2, nil, nil}]
  end

  test "a wait goes on while its reason stays, and a new reason starts a new wait", %{
    order: order,
    timesheet: timesheet
  } do
    :ok = Timesheets.workbench_wait_started(@system, timesheet, "full", @t1)
    :ok = Timesheets.workbench_wait_started(@system, timesheet, "full", @t2)
    assert lines(timesheet) == [{:workbench_wait, @t1, nil, "full"}]

    :ok = Timesheets.workbench_wait_started(@system, timesheet, "none", @t2)
    :ok = Timesheets.workbench_wait_ended(@system, timesheet, @t3)

    assert lines(timesheet) == [
             {:workbench_wait, @t1, @t2, "full"},
             {:workbench_wait, @t2, @t3, "none"}
           ]
  end

  test "a Turn and a wait do not end each other", %{order: order, timesheet: timesheet} do
    :ok = Timesheets.workbench_wait_started(@system, timesheet, "full", @t1)
    :ok = Timesheets.turn_started(@system, timesheet, @t2)
    :ok = Timesheets.workbench_wait_ended(@system, timesheet, @t3)
    assert lines(timesheet) == [{:workbench_wait, @t1, @t3, "full"}, {:turn, @t2, nil, nil}]
  end

  test "writes at the same moment lose no Line, and each has its version", %{order: order} do
    item = item(order)
    Timesheets.subscribe_timesheets(@user, order)

    {:ok, timesheet} =
      fn -> Sandbox.unboxed_run(Repo, fn -> Timesheets.create_timesheet(@system, item) end) end
      |> Task.async()
      |> Task.await()

    on_exit(fn -> Sandbox.unboxed_run(Repo, fn -> Repo.delete!(timesheet) end) end)

    [
      &Timesheets.turn_started(@system, timesheet, &1),
      &Timesheets.workbench_wait_started(
        @system,
        timesheet,
        "reason #{DateTime.to_unix(&1)}",
        &1
      )
    ]
    |> Enum.map(fn start ->
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          for n <- 1..20, do: :ok = start.(DateTime.shift(@t1, second: n))
        end)
      end)
    end)
    |> Task.await_many()

    {:ok, written} =
      Sandbox.unboxed_run(Repo, fn ->
        with {:ok, timesheet} <- Timesheets.fetch_timesheet(@user, item.id),
             do: {:ok, Timesheets.preload(timesheet)}
      end)

    assert written.version == 40
    assert Enum.frequencies_by(written.lines, & &1.kind) == %{turn: 20, workbench_wait: 20}

    assert written.lines
           |> Enum.filter(&is_nil(&1.ended_at))
           |> Enum.map(& &1.kind)
           |> Enum.sort() ==
             [:turn, :workbench_wait]

    versions =
      for _ <- 1..40 do
        assert_received {:updated, %Timesheet{version: version}}
        version
      end

    assert Enum.sort(versions) == Enum.to_list(1..40)
  end

  test "a Work Item has one Timesheet, however often it is created", %{order: order} do
    item = item(order)
    assert {:error, :not_found} = Timesheets.fetch_timesheet(@user, item.id)
    assert {:ok, %Timesheet{version: 0} = timesheet} = Timesheets.create_timesheet(@system, item)
    :ok = Timesheets.turn_started(@system, timesheet, @t1)

    assert {:ok, %Timesheet{version: 1} = again} = Timesheets.create_timesheet(@system, item)
    assert again.id == timesheet.id
    assert {:ok, again} == Timesheets.fetch_timesheet(@user, item.id)
  end

  test "a Work Order's Timesheets are listed, and preload their Lines", %{
    order: order,
    timesheet: timesheet
  } do
    second = timesheet(order)
    _elsewhere = timesheet(%WorkOrder{id: Ids.new_work_order_id()})
    :ok = Timesheets.turn_started(@system, timesheet, @t1)

    assert {:ok, bare} = Timesheets.list_timesheets(@user, order)
    assert bare |> Enum.map(& &1.id) |> Enum.sort() == Enum.sort([timesheet.id, second.id])
    refute Enum.any?(bare, &Ecto.assoc_loaded?(&1.lines))
    assert bare |> Timesheets.preload() |> Enum.flat_map(& &1.lines) |> length() == 1
  end

  test "a Line that started earlier comes first, whenever it was written", %{
    order: order,
    timesheet: timesheet
  } do
    :ok = Timesheets.turn_started(@system, timesheet, @t2)
    :ok = Timesheets.workbench_wait_started(@system, timesheet, "full", @t1)
    assert lines(timesheet) == [{:workbench_wait, @t1, nil, "full"}, {:turn, @t2, nil, nil}]
  end

  test "a subscriber hears which Timesheet of the Work Order changed, without its Lines", %{
    order: order,
    timesheet: timesheet
  } do
    elsewhere = timesheet(%WorkOrder{id: Ids.new_work_order_id()})
    :ok = Timesheets.subscribe_timesheets(@user, order)

    :ok = Timesheets.turn_started(@system, elsewhere, @t1)
    refute_received {:updated, _}

    :ok = Timesheets.turn_started(@system, timesheet, @t1)
    assert_received {:updated, %Timesheet{version: 1} = changed}
    refute Ecto.assoc_loaded?(changed.lines)
    assert {:ok, [^changed]} = Timesheets.list_timesheets(@user, order)

    :ok = Timesheets.turn_ended(@system, timesheet, @t2)
    assert_received {:updated, %Timesheet{version: 2} = ended}
    assert {ended.id, ended.work_item_id} == {changed.id, changed.work_item_id}
    assert %Timesheet{lines: [%Line{ended_at: @t2}]} = Timesheets.preload(ended)

    :ok = Timesheets.turn_ended(@system, timesheet, @t3)
    refute_received {:updated, _}
  end

  test "only Matara writes, and a Worker cannot read", %{order: order, timesheet: timesheet} do
    refused = {:error, :forbidden}
    assert Timesheets.turn_started(@user, timesheet, @t1) == refused
    assert Timesheets.turn_ended(@user, timesheet, @t1) == refused
    assert Timesheets.workbench_wait_started(@user, timesheet, "full", @t1) == refused
    assert Timesheets.workbench_wait_ended(@user, timesheet, @t1) == refused
    assert Timesheets.create_timesheet(@user, item(order)) == refused
    assert Timesheets.list_timesheets(%Scope{kind: :worker}, order) == refused
    assert Timesheets.subscribe_timesheets(%Scope{kind: :worker}, order) == refused
  end
end
