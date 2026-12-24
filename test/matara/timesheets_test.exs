defmodule Matara.TimesheetsTest do
  use Matara.DataCase, async: true

  alias Ecto.Adapters.SQL.Sandbox
  alias Matara.Access.Scope
  alias Matara.Ids
  alias Matara.Timesheets
  alias Matara.Timesheets.Line
  alias Matara.Timesheets.Timesheet

  @system Scope.system()
  @user %Scope{kind: :user, role: :member}

  @t1 ~U[2026-12-24 10:00:00.000000Z]
  @t2 ~U[2026-12-24 10:01:00.000000Z]
  @t3 ~U[2026-12-24 10:02:00.000000Z]

  setup do
    %{order: to_string(Ids.new_work_order_id()), id: to_string(Ids.new_work_item_id())}
  end

  defp lines(order) do
    {:ok, [timesheet]} = Timesheets.list_timesheets(@user, order)

    for line <- Timesheets.preload(timesheet).lines,
        do: {line.kind, line.started_at, line.ended_at, line.reason}
  end

  test "a Turn is open until it ends", %{order: order, id: id} do
    assert :ok = Timesheets.turn_started(@system, order, id, @t1)
    assert lines(order) == [{:turn, @t1, nil, nil}]

    assert :ok = Timesheets.turn_ended(@system, id, @t2)
    assert :ok = Timesheets.turn_ended(@system, id, @t3)
    assert lines(order) == [{:turn, @t1, @t2, nil}]
  end

  test "a Turn that starts ends the one still open", %{order: order, id: id} do
    :ok = Timesheets.turn_started(@system, order, id, @t1)
    :ok = Timesheets.turn_started(@system, order, id, @t2)
    assert lines(order) == [{:turn, @t1, @t2, nil}, {:turn, @t2, nil, nil}]
  end

  test "a wait goes on while its reason stays, and a new reason starts a new wait", %{
    order: order,
    id: id
  } do
    :ok = Timesheets.workbench_wait_started(@system, order, id, "full", @t1)
    :ok = Timesheets.workbench_wait_started(@system, order, id, "full", @t2)
    assert lines(order) == [{:workbench_wait, @t1, nil, "full"}]

    :ok = Timesheets.workbench_wait_started(@system, order, id, "none", @t2)
    :ok = Timesheets.workbench_wait_ended(@system, id, @t3)

    assert lines(order) == [
             {:workbench_wait, @t1, @t2, "full"},
             {:workbench_wait, @t2, @t3, "none"}
           ]
  end

  test "a Turn and a wait do not end each other", %{order: order, id: id} do
    :ok = Timesheets.workbench_wait_started(@system, order, id, "full", @t1)
    :ok = Timesheets.turn_started(@system, order, id, @t2)
    :ok = Timesheets.workbench_wait_ended(@system, id, @t3)
    assert lines(order) == [{:workbench_wait, @t1, @t3, "full"}, {:turn, @t2, nil, nil}]
  end

  test "writes at the same moment lose no Line, and each has its version", %{order: order, id: id} do
    Timesheets.subscribe_timesheets(@user, order)

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.delete_all(from t in Timesheet, where: t.work_item_id == ^id)
      end)
    end)

    [
      &Timesheets.turn_started(@system, order, id, &1),
      &Timesheets.workbench_wait_started(@system, order, id, "reason #{DateTime.to_unix(&1)}", &1)
    ]
    |> Enum.map(fn start ->
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          for n <- 1..20, do: :ok = start.(DateTime.shift(@t1, second: n))
        end)
      end)
    end)
    |> Task.await_many()

    timesheet =
      Sandbox.unboxed_run(Repo, fn ->
        Timesheet |> Repo.get_by!(work_item_id: id) |> Repo.preload(:lines)
      end)

    assert timesheet.version == 40
    assert Enum.frequencies_by(timesheet.lines, & &1.kind) == %{turn: 20, workbench_wait: 20}

    assert timesheet.lines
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

  test "a Work Order's Timesheets are listed, and preload their Lines", %{
    order: order,
    id: id
  } do
    second = to_string(Ids.new_work_item_id())
    elsewhere = to_string(Ids.new_work_order_id())
    :ok = Timesheets.turn_started(@system, order, id, @t1)
    :ok = Timesheets.turn_started(@system, order, second, @t1)
    :ok = Timesheets.turn_started(@system, elsewhere, to_string(Ids.new_work_item_id()), @t1)

    assert {:ok, bare} = Timesheets.list_timesheets(@user, order)
    assert bare |> Enum.map(&to_string(&1.work_item_id)) |> Enum.sort() == Enum.sort([id, second])
    refute Enum.any?(bare, &Ecto.assoc_loaded?(&1.lines))

    assert [%Timesheet{lines: [%Line{}]}, %Timesheet{lines: [%Line{}]}] =
             Timesheets.preload(bare)
  end

  test "a Line that started earlier comes first, whenever it was written", %{order: order, id: id} do
    :ok = Timesheets.turn_started(@system, order, id, @t2)
    :ok = Timesheets.workbench_wait_started(@system, order, id, "full", @t1)
    assert lines(order) == [{:workbench_wait, @t1, nil, "full"}, {:turn, @t2, nil, nil}]
  end

  test "a subscriber hears which Timesheet of the Work Order changed, without its Lines", %{
    order: order,
    id: id
  } do
    elsewhere = to_string(Ids.new_work_order_id())
    :ok = Timesheets.subscribe_timesheets(@user, order)

    :ok = Timesheets.turn_started(@system, elsewhere, to_string(Ids.new_work_item_id()), @t1)
    refute_received {:updated, _}

    :ok = Timesheets.turn_started(@system, order, id, @t1)
    assert_received {:updated, %Timesheet{version: 1} = changed}
    refute Ecto.assoc_loaded?(changed.lines)
    assert {:ok, [^changed]} = Timesheets.list_timesheets(@user, order)

    :ok = Timesheets.turn_ended(@system, id, @t2)
    assert_received {:updated, %Timesheet{version: 2} = ended}
    assert {ended.id, ended.work_item_id} == {changed.id, changed.work_item_id}
    assert %Timesheet{lines: [%Line{ended_at: @t2}]} = Timesheets.preload(ended)

    :ok = Timesheets.turn_ended(@system, id, @t3)
    refute_received {:updated, _}
  end

  test "only Matara writes and only a user reads", %{order: order, id: id} do
    refused = {:error, :forbidden}
    assert Timesheets.turn_started(@user, order, id, @t1) == refused
    assert Timesheets.turn_ended(@user, id, @t1) == refused
    assert Timesheets.workbench_wait_started(@user, order, id, "full", @t1) == refused
    assert Timesheets.workbench_wait_ended(@user, id, @t1) == refused
    assert Timesheets.list_timesheets(@system, order) == refused
    assert Timesheets.subscribe_timesheets(@system, order) == refused
  end
end
