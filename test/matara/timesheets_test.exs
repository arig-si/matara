defmodule Matara.TimesheetsTest do
  use Matara.DataCase, async: true

  alias Matara.Access.Scope
  alias Matara.Ids
  alias Matara.Timesheets
  alias Matara.Timesheets.Timesheet

  @system Scope.system()
  @user %Scope{kind: :user, role: :member}

  @t1 ~U[2026-12-24 10:00:00.000000Z]
  @t2 ~U[2026-12-24 10:01:00.000000Z]
  @t3 ~U[2026-12-24 10:02:00.000000Z]

  setup do
    %{id: to_string(Ids.new_work_item_id())}
  end

  defp timesheet(id) do
    {:ok, [timesheet]} = Timesheets.list_timesheets(@user, [id])
    timesheet
  end

  test "a Turn is open until it ends", %{id: id} do
    assert :ok = Timesheets.turn_started(@system, id, @t1)
    assert timesheet(id).turns == [%{started_at: @t1, ended_at: nil}]

    assert :ok = Timesheets.turn_ended(@system, id, @t2)
    assert :ok = Timesheets.turn_ended(@system, id, @t3)
    assert timesheet(id).turns == [%{started_at: @t1, ended_at: @t2}]
  end

  test "a Turn that starts ends the one still open", %{id: id} do
    :ok = Timesheets.turn_started(@system, id, @t1)
    :ok = Timesheets.turn_started(@system, id, @t2)

    assert timesheet(id).turns == [
             %{started_at: @t1, ended_at: @t2},
             %{started_at: @t2, ended_at: nil}
           ]
  end

  test "a wait goes on while its reason stays, and a new reason starts a new wait", %{id: id} do
    :ok = Timesheets.workbench_wait_started(@system, id, "full", @t1)
    :ok = Timesheets.workbench_wait_started(@system, id, "full", @t2)
    assert timesheet(id).workbench_waits == [%{started_at: @t1, ended_at: nil, reason: "full"}]

    :ok = Timesheets.workbench_wait_started(@system, id, "none", @t2)
    :ok = Timesheets.workbench_wait_ended(@system, id, @t3)

    assert timesheet(id).workbench_waits == [
             %{started_at: @t1, ended_at: @t2, reason: "full"},
             %{started_at: @t2, ended_at: @t3, reason: "none"}
           ]
  end

  test "every Work Item asked for has a Timesheet, in the order asked", %{id: id} do
    other = to_string(Ids.new_work_item_id())
    :ok = Timesheets.turn_started(@system, id, @t1)

    assert {:ok,
            [
              %Timesheet{work_item_id: ^other, turns: [], workbench_waits: []},
              %Timesheet{work_item_id: ^id, turns: [_]}
            ]} = Timesheets.list_timesheets(@user, [other, id])
  end

  test "a subscriber hears of each change to the Work Items it asked for", %{id: id} do
    other = to_string(Ids.new_work_item_id())
    :ok = Timesheets.subscribe(@user, [id])

    :ok = Timesheets.turn_started(@system, other, @t1)
    :ok = Timesheets.turn_started(@system, id, @t1)
    assert_received {:timesheet_changed, ^id}
    refute_received {:timesheet_changed, _}

    :ok = Timesheets.turn_ended(@system, id, @t2)
    assert_received {:timesheet_changed, ^id}

    :ok = Timesheets.turn_ended(@system, id, @t3)
    refute_received {:timesheet_changed, _}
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
    assert Timesheets.subscribe(@system, [id]) == refused
  end
end
