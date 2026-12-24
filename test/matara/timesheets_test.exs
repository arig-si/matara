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
    %{id: to_string(Ids.new_work_item_id())}
  end

  defp lines(id) do
    {:ok, [timesheet]} = Timesheets.list_timesheets(@user, [id])
    for line <- timesheet.lines, do: {line.kind, line.started_at, line.ended_at, line.reason}
  end

  test "a Turn is open until it ends", %{id: id} do
    assert :ok = Timesheets.turn_started(@system, id, @t1)
    assert lines(id) == [{:turn, @t1, nil, nil}]

    assert :ok = Timesheets.turn_ended(@system, id, @t2)
    assert :ok = Timesheets.turn_ended(@system, id, @t3)
    assert lines(id) == [{:turn, @t1, @t2, nil}]
  end

  test "a Turn that starts ends the one still open", %{id: id} do
    :ok = Timesheets.turn_started(@system, id, @t1)
    :ok = Timesheets.turn_started(@system, id, @t2)
    assert lines(id) == [{:turn, @t1, @t2, nil}, {:turn, @t2, nil, nil}]
  end

  test "a wait goes on while its reason stays, and a new reason starts a new wait", %{id: id} do
    :ok = Timesheets.workbench_wait_started(@system, id, "full", @t1)
    :ok = Timesheets.workbench_wait_started(@system, id, "full", @t2)
    assert lines(id) == [{:workbench_wait, @t1, nil, "full"}]

    :ok = Timesheets.workbench_wait_started(@system, id, "none", @t2)
    :ok = Timesheets.workbench_wait_ended(@system, id, @t3)

    assert lines(id) == [
             {:workbench_wait, @t1, @t2, "full"},
             {:workbench_wait, @t2, @t3, "none"}
           ]
  end

  test "a Turn and a wait do not end each other", %{id: id} do
    :ok = Timesheets.workbench_wait_started(@system, id, "full", @t1)
    :ok = Timesheets.turn_started(@system, id, @t2)
    :ok = Timesheets.workbench_wait_ended(@system, id, @t3)
    assert lines(id) == [{:workbench_wait, @t1, @t3, "full"}, {:turn, @t2, nil, nil}]
  end

  test "writes at the same moment lose no Line, and each has its version", %{id: id} do
    Timesheets.subscribe_timesheets(@user, [id])

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.delete_all(from t in Timesheet, where: t.work_item_id == ^id)
      end)
    end)

    [
      &Timesheets.turn_started(@system, id, &1),
      &Timesheets.workbench_wait_started(@system, id, "reason #{DateTime.to_unix(&1)}", &1)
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

  test "every Work Item asked for has a Timesheet, in the order asked", %{id: id} do
    other = to_string(Ids.new_work_item_id())
    :ok = Timesheets.turn_started(@system, id, @t1)

    assert {:ok,
            [%Timesheet{version: 0, lines: []} = first, %Timesheet{lines: [%Line{}]} = second]} =
             Timesheets.list_timesheets(@user, [other, id])

    assert Enum.map([first, second], &to_string(&1.work_item_id)) == [other, id]
  end

  test "a Line that started earlier comes first, whenever it was written", %{id: id} do
    :ok = Timesheets.turn_started(@system, id, @t2)
    :ok = Timesheets.workbench_wait_started(@system, id, "full", @t1)
    assert lines(id) == [{:workbench_wait, @t1, nil, "full"}, {:turn, @t2, nil, nil}]
  end

  test "a subscriber hears which Timesheet changed and its version, without the Lines", %{id: id} do
    other = to_string(Ids.new_work_item_id())
    :ok = Timesheets.subscribe_timesheets(@user, [id])

    :ok = Timesheets.turn_started(@system, other, @t1)
    :ok = Timesheets.turn_started(@system, id, @t1)
    assert_received {:updated, %Timesheet{version: 1} = changed}
    refute_received {:updated, _}
    refute Ecto.assoc_loaded?(changed.lines)

    assert {:ok, [kept]} = Timesheets.list_timesheets(@user, [id])
    assert {kept.id, kept.work_item_id, kept.version} == {changed.id, changed.work_item_id, 1}

    :ok = Timesheets.turn_ended(@system, id, @t2)
    assert_received {:updated, %Timesheet{version: 2}}

    :ok = Timesheets.turn_ended(@system, id, @t3)
    refute_received {:updated, _}
  end

  test "only Matara writes and only a user reads", %{id: id} do
    refused = {:error, :forbidden}
    assert Timesheets.turn_started(@user, id, @t1) == refused
    assert Timesheets.turn_ended(@user, id, @t1) == refused
    assert Timesheets.workbench_wait_started(@user, id, "full", @t1) == refused
    assert Timesheets.workbench_wait_ended(@user, id, @t1) == refused
    assert Timesheets.list_timesheets(@system, [id]) == refused
    assert Timesheets.subscribe_timesheets(@system, [id]) == refused
  end
end
