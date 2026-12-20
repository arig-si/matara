defmodule Matara.Runtime.CurrentRunTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.Ids
  alias Matara.Runtime
  alias Matara.Runtime.Views.CurrentRun

  setup do
    scope = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    %{scope: scope, order: work_order_fixture(scope)}
  end

  describe "get_current_run!/2" do
    test "derives the current Run of a Work Item", ctx do
      item = ctx.order.root_item_id
      {:ok, _} = Runtime.report_state(Scope.system(), item, %{"value" => "running", "run" => 1})

      assert %CurrentRun{run: 1, not_responding: nil, setup_output: nil} =
               Runtime.get_current_run!(ctx.scope, item)
    end

    test "raises before the Work Item runs", ctx do
      assert_raise Ecto.NoResultsError, fn ->
        Runtime.get_current_run!(ctx.scope, ctx.order.root_item_id)
      end
    end

    test "raises for a Work Item that does not exist", ctx do
      assert_raise Ecto.NoResultsError, fn ->
        Runtime.get_current_run!(ctx.scope, to_string(Ids.new_work_item_id()))
      end
    end
  end

  describe "list_current_runs/3" do
    test "lists the current Run of each Work Item of a Work Order", ctx do
      item = ctx.order.root_item_id
      {:ok, _} = Runtime.report_state(Scope.system(), item, %{"value" => "running", "run" => 1})

      assert {:ok, %{data: [%CurrentRun{id: id, run: 1}], next_after: nil}} =
               Runtime.list_current_runs(ctx.scope, ctx.order.id, %{})

      assert to_string(id) == item
    end
  end

  describe "derive/2" do
    test "tells since when an unheard Run is not responding" do
      since = DateTime.utc_now()

      assert %{not_responding: %{since: ^since, run: 2, heard_at: nil}} =
               CurrentRun.derive(%CurrentRun{run: 2, not_responding_count: 1}, %{since: since})
    end
  end

  describe "shows_setup_output?/2" do
    test "shows the setup output of a Run that gave up while its Work Item is worked on" do
      run = %CurrentRun{blocker: %{"reason" => "gave_up"}}

      assert CurrentRun.shows_setup_output?(run, %{state: "in_work"})
      refute CurrentRun.shows_setup_output?(run, %{state: "paused"})
      refute CurrentRun.shows_setup_output?(%CurrentRun{}, %{state: "in_work"})
    end
  end
end
