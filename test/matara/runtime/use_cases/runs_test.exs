defmodule Matara.Runtime.UseCases.RunsTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Encryption
  alias Matara.Ids
  alias Matara.Revisions
  alias Matara.Runtime
  alias Matara.Runtime.Views.CurrentRun

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    %{owner: owner, member: member}
  end

  setup ctx do
    {:ok, floor} = CrossContext.create_floor(ctx.owner, %{"name" => "Runners"})
    {:ok, %{data: [group]}} = Revisions.list_groups(ctx.owner, floor.default_revision_id, %{})

    {:ok, _station} =
      ByID.create_station(ctx.owner, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "lead"
      })

    {:ok, work_order, _version} =
      submit_work_order(ctx.member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Deliver",
        "budget_nano" => 100
      })

    %{work_order: work_order, root: to_string(work_order.root_work_item_id)}
  end

  describe "get_current_run!/2" do
    test "derives the current Run of a Work Item", ctx do
      item = ctx.root
      current_run_fixture(item)

      assert %CurrentRun{run: 1, not_responding: nil, setup_output: nil} =
               Runtime.get_current_run!(ctx.owner, item)
    end

    test "shows the setup output of a Run that gave up", ctx do
      ciphertext = Encryption.encrypt("npm ERR!", "work item setup output")

      run =
        current_run_fixture(ctx.root, %{
          blocker: %{"reason" => "gave_up"},
          setup_output_ciphertext: ciphertext
        })

      commit_work_item(worker_scope(ctx.root), ctx.root, %{"understanding" => "Deliver"})
      assert %{setup_output: "npm ERR!"} = Runtime.get_current_run!(ctx.owner, ctx.root)

      run |> Ecto.Changeset.change(setup_output_ciphertext: "corrupt") |> Repo.update!()
      assert %{setup_output: nil} = Runtime.get_current_run!(ctx.owner, ctx.root)
    end

    test "raises before the Work Item runs", ctx do
      assert_raise Ecto.NoResultsError, fn ->
        Runtime.get_current_run!(ctx.owner, ctx.root)
      end
    end

    test "raises for a Work Item that does not exist", ctx do
      assert_raise Ecto.NoResultsError, fn ->
        Runtime.get_current_run!(ctx.owner, to_string(Ids.new_work_item_id()))
      end
    end
  end

  describe "list_current_runs/3" do
    test "lists the current Run of each Work Item of a Work Order", ctx do
      item = ctx.root
      current_run_fixture(item)

      assert {:ok, %{data: [%CurrentRun{id: id, run: 1}], next_after: nil}} =
               Runtime.list_current_runs(ctx.owner, ctx.work_order.id, %{})

      assert to_string(id) == item
    end
  end
end
