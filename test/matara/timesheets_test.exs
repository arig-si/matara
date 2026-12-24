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

  test "writes at the same moment lose no Line, and their messages keep the order", %{id: id} do
    Timesheets.subscribe_timesheets(@user, [id])

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.delete_all(from t in Timesheet, where: t.work_item_id == ^id)
      end)
    end)

    writes =
      for n <- 1..10,
          write <- [
            &Timesheets.turn_started(@system, id, &1),
            &Timesheets.workbench_wait_started(@system, id, "reason #{n}", &1)
          ],
          do: fn -> Sandbox.unboxed_run(Repo, fn -> write.(@t1) end) end

    assert writes
           |> Task.async_stream(& &1.(), max_concurrency: 8)
           |> Enum.all?(&(&1 == {:ok, :ok}))

    lines =
      Sandbox.unboxed_run(Repo, fn -> Repo.all(from l in Line, where: l.work_item_id == ^id) end)

    assert %{turn: 10, workbench_wait: 10} = Enum.frequencies_by(lines, & &1.kind)

    assert %{turn: 1, workbench_wait: 1} =
             lines |> Enum.filter(&is_nil(&1.ended_at)) |> Enum.frequencies_by(& &1.kind)

    for count <- 1..20 do
      assert_received {:updated, timesheet}
      assert length(timesheet.lines) == count
    end
  end

  test "every Work Item asked for has a Timesheet, in the order asked", %{id: id} do
    other = to_string(Ids.new_work_item_id())
    :ok = Timesheets.turn_started(@system, id, @t1)

    assert {:ok, [%Timesheet{lines: []} = first, %Timesheet{lines: [%Line{}]} = second]} =
             Timesheets.list_timesheets(@user, [other, id])

    assert Enum.map([first, second], &to_string(&1.work_item_id)) == [other, id]
  end

  test "a Line that started earlier comes first, whenever it was written", %{id: id} do
    Timesheets.subscribe_timesheets(@user, [id])
    :ok = Timesheets.turn_started(@system, id, @t2)
    :ok = Timesheets.workbench_wait_started(@system, id, "full", @t1)

    assert [{:workbench_wait, @t1, nil, "full"}, {:turn, @t2, nil, nil}] = lines(id)
    assert_received {:updated, %Timesheet{lines: [%Line{kind: :turn}]}}

    assert_received {:updated,
                     %Timesheet{lines: [%Line{kind: :workbench_wait}, %Line{kind: :turn}]}}
  end

  test "a subscriber gets the Timesheets it asked for as they change", %{id: id} do
    other = to_string(Ids.new_work_item_id())
    :ok = Timesheets.subscribe_timesheets(@user, [id])

    :ok = Timesheets.turn_started(@system, other, @t1)
    :ok = Timesheets.turn_started(@system, id, @t1)
    assert_received {:updated, timesheet}
    assert {:ok, [^timesheet]} = Timesheets.list_timesheets(@user, [id])
    refute_received {:updated, _}

    :ok = Timesheets.turn_ended(@system, id, @t2)
    assert_received {:updated, %Timesheet{lines: [%Line{ended_at: @t2}]}}

    :ok = Timesheets.turn_ended(@system, id, @t3)
    refute_received {:updated, _}
  end

  test "only Matara writes and only a user reads", %{id: id} do
    writes = [
      Timesheets.turn_started(@user, id, @t1),
      Timesheets.turn_ended(@user, id, @t1),
      Timesheets.workbench_wait_started(@user, id, "full", @t1),
      Timesheets.workbench_wait_ended(@user, id, @t1)
    ]

    for write <- writes,
        do: assert(write == {:error, {:forbidden, "Only Matara can write Timesheets."}})

    refused = {:error, {:forbidden, "Only a user can read Timesheets."}}
    assert Timesheets.list_timesheets(@system, [id]) == refused
    assert Timesheets.subscribe_timesheets(@system, [id]) == refused
  end
end
