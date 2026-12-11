defmodule Matara.Runtime.RunnerViewTest do
  use Matara.DataCase, async: true

  import Ecto.Query

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Access.Tokens
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.EventStore
  alias Matara.EventStore.Subscriber
  alias Matara.Extensions
  alias Matara.Revisions
  alias Matara.Runtime
  alias Matara.Work
  alias Matara.Work.Projections
  alias Matara.Work.Views.WorkItem

  @runtime %Scope{kind: :runtime}
  @identifier "com.example.tickets"
  @station_data %{"queues" => ["billing"]}

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Runner view"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    station = fn attrs ->
      {:ok, station} =
        ByID.create_station(
          owner,
          floor.default_revision_id,
          Map.put(attrs, "group_id", group.id)
        )

      station
    end

    {:ok, _} = Extensions.register(owner, @identifier, %{"address" => "http://localhost:8000"})
    lead = station.(%{"name" => "lead", "extensions" => %{@identifier => @station_data}})
    packer = station.(%{"name" => "packer"})

    {:ok, submitted} =
      Work.submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Prepare the delivery",
        "acceptance" => "It is delivered",
        "budget_nano" => 100
      })

    root = to_string(submitted.root_work_item_id)
    supplier = worker_scope(root, lead.id)

    {:ok, work_order} =
      Work.create_child_work_item(supplier, root, %{
        "title" => "Packing",
        "request" => "Pack it",
        "budget_nano" => 40,
        "supplier" => "packer"
      })

    [child] = work_order.work_items[submitted.root_work_item_id].child_ids
    child = to_string(child)

    projection = %{
      Projections.Inbox.projection()
      | name: "work_item_inbox_#{System.unique_integer([:positive])}"
    }

    start_supervised!({Subscriber, {projection, callers: [self()]}})

    %{
      owner: owner,
      member: member,
      floor: floor,
      lead: lead,
      packer: packer,
      projection: projection,
      stream: to_string(submitted.id),
      work_order_id: submitted.id,
      root: root,
      child: child,
      supplier: supplier,
      packer_runner: worker_scope(child, packer.id)
    }
  end

  defp settle(ctx) do
    {:ok, events} = EventStore.read(ctx.stream)
    :ok = EventStore.await_subscriber(ctx.projection, ctx.stream, length(events))
  end

  defp ended_ago(id, seconds) do
    ended_at = DateTime.shift(DateTime.utc_now(), second: -seconds)
    {1, _} = Repo.update_all(from(i in WorkItem, where: i.id == ^id), set: [ended_at: ended_at])
  end

  describe "get_runner_view/2" do
    test "gives a root Work Item's runner its view, naming the Work Order's customer", ctx do
      {:ok, _} =
        Work.commit_work_item(ctx.packer_runner, ctx.child, %{"understanding" => "Ok"})

      {:ok, _} = Work.report_spend(ctx.supplier, ctx.root, %{"amount_nano" => 7})

      {:ok, _} =
        Runtime.report_session(ctx.supplier, ctx.root, %{"status" => "working", "run" => 0})

      settle(ctx)

      assert {:ok, view} = Runtime.get_runner_view(ctx.supplier, ctx.root)

      assert %{
               title: "Delivery",
               request: "Prepare the delivery",
               acceptance: "It is delivered",
               commitment: nil,
               result: nil,
               state: "in_handoff",
               attempt: 1,
               push_back_round: 0,
               budget_nano: 100,
               spent_nano: 7,
               attachments: [],
               unread: 1,
               actual: nil,
               session: %{"status" => "working"},
               kind: "work_order",
               customer_id: nil,
               customer_station_name: nil
             } = view

      assert to_string(view.work_item_id) == ctx.root
      assert view.work_order_id == ctx.work_order_id
      assert view.submitted_by == %{kind: "user", id: ctx.member.subject_id}
      assert view.station.name == "lead"
      assert is_integer(view.handoff_rounds)
      assert [%{name: "packer", load: 1}] = view.stations
    end

    test "names the customer Station of a child Work Item", ctx do
      assert {:ok, view} = Runtime.get_runner_view(ctx.packer_runner, ctx.child)

      assert %{
               title: "Packing",
               kind: "work_item",
               customer_id: nil,
               submitted_by: nil,
               customer_station_name: "lead",
               budget_nano: 40
             } = view

      assert view.station.name == "packer"
    end

    test "is only for the runner of the Work Item", ctx do
      assert {:error, {:forbidden, _}} = Runtime.get_runner_view(ctx.member, ctx.root)

      assert {:error, {:forbidden, message}} =
               Runtime.get_runner_view(ctx.packer_runner, ctx.root)

      assert message ==
               "Only the Runner of Work Item #{ctx.root} can read the Runner's view of it."

      assert {:error, {:forbidden, _}} = Runtime.get_runner_view(@runtime, ctx.root)

      assert {:error, :not_found} =
               Runtime.get_runner_view(ctx.packer_runner, missing_work_item_id())

      assert {:error, {:forbidden, _}} =
               Runtime.get_runner_view(stranger_scope(ctx.root, ctx.lead.id, 2), ctx.root)
    end
  end

  describe "get_runner_bootstrap/2" do
    test "adds the Floor, the Revision and the Station's setup", ctx do
      assert {:ok, bootstrap} = Runtime.get_runner_bootstrap(ctx.supplier, ctx.root)

      assert %{floor_id: floor_id, floor_name: "Runner view", revision_number: number} =
               bootstrap

      assert floor_id == ctx.floor.id
      assert is_integer(number)
      assert Map.has_key?(bootstrap.station, :setup)
      assert bootstrap.title == "Delivery"
    end
  end

  describe "extension_for_runner/3" do
    test "gives the extension with its context", ctx do
      assert {:ok, %{context: context, station_data: @station_data}} =
               Runtime.extension_for_runner(ctx.supplier, ctx.root, @identifier)

      assert %{
               "floor_name" => "Runner view",
               "station_name" => "lead",
               "work_item_id" => root,
               "work_order_id" => work_order_id,
               "run" => 1
             } = context

      assert root == ctx.root |> TypeID.from_string!() |> TypeID.uuid()
      assert work_order_id == TypeID.uuid(ctx.work_order_id)
    end

    test "refuses an undeclared extension, a token with no Run and an ended Work Item", ctx do
      assert {:error, :undeclared_extension} =
               Runtime.extension_for_runner(ctx.packer_runner, ctx.child, @identifier)

      assert {:error, {:rule, _}} =
               Runtime.extension_for_runner(%{ctx.supplier | run: nil}, ctx.root, @identifier)

      {:ok, _} = Work.cancel_work_item(ctx.member, ctx.root, %{"reason" => "Late"})

      assert {:error, :item_ended} =
               Runtime.extension_for_runner(ctx.supplier, ctx.root, @identifier)
    end

    test "is only for the runner of the Work Item", ctx do
      assert {:error, {:forbidden, _}} =
               Runtime.extension_for_runner(ctx.member, ctx.root, @identifier)

      assert {:error, {:forbidden, message}} =
               Runtime.extension_for_runner(ctx.packer_runner, ctx.root, @identifier)

      assert message ==
               "Only the Runner of Work Item #{ctx.root} can read the extensions of it."

      assert {:error, :not_found} =
               Runtime.extension_for_runner(
                 ctx.packer_runner,
                 missing_work_item_id(),
                 @identifier
               )

      assert {:error, :not_found} = Runtime.extension_for_runner(ctx.supplier, ctx.root, "nope")
    end
  end

  describe "refresh_scope/1 for a runner" do
    setup ctx do
      {:ok, %{token: raw}} = Runtime.mint_runner_token(@runtime, ctx.root, %{"run" => 2})
      {:ok, token} = Tokens.fetch_by_raw(raw)
      {:ok, scope} = Runtime.authenticate_runner_token(token)
      %{scope: scope, token: token}
    end

    test "gives the scope again while the Work Item has not ended", ctx do
      assert CrossContext.refresh_scope(ctx.scope) == {:ok, ctx.scope}
    end

    test "keeps the scope valid for one hour after the Work Item ended", ctx do
      {:ok, _} = Work.cancel_work_item(ctx.member, ctx.root, %{"reason" => "Late"})
      ended_ago(ctx.root, 3590)
      assert {:ok, _} = CrossContext.refresh_scope(ctx.scope)
      ended_ago(ctx.root, 3600)
      assert {:error, :work_item_ended} = CrossContext.refresh_scope(ctx.scope)
    end

    test "refuses another Work Item's scope and other scopes", ctx do
      assert {:error, :principal_mismatch} =
               CrossContext.refresh_scope(%{ctx.scope | subject_id: ctx.child})

      assert {:error, :principal_mismatch} = Runtime.refresh_runner_scope(ctx.member, ctx.token)
    end

    test "refuses a revoked token", ctx do
      {:ok, _} = Runtime.revoke_runner_token(ctx.owner, ctx.token)
      assert {:error, :token_not_found} = CrossContext.refresh_scope(ctx.scope)
    end
  end

  describe "runner_command_allowed/1" do
    test "refuses a runner whose own Work Item is paused, and says why", ctx do
      {:ok, _} =
        Work.commit_work_item(ctx.packer_runner, ctx.child, %{"understanding" => "Ok"})

      assert :ok = Runtime.runner_command_allowed(ctx.packer_runner)
      {:ok, _} = Work.report_spend(ctx.packer_runner, ctx.child, %{"amount_nano" => 40})

      assert {:error, {:rule, message}} = Runtime.runner_command_allowed(ctx.packer_runner)
      assert message =~ "Work Item #{ctx.child} is paused because its budget ran out."
      assert :ok = Runtime.runner_command_allowed(ctx.supplier)
      assert :ok = Runtime.runner_command_allowed(ctx.member)
    end
  end

  describe "work_item_ended?/1 and subscribe_work_item_ended/1" do
    test "tells the subscriber when the Work Item ends", ctx do
      :ok = Work.subscribe_work_item_ended(ctx.child)
      item = Work.get_work_item!(ctx.packer_runner, ctx.child)
      refute Work.work_item_ended?(item)

      {:ok, _} = Work.cancel_work_item(ctx.supplier, ctx.child, %{"reason" => "Late"})
      settle(ctx)

      child = ctx.child
      assert_receive {:work_item_ended, ^child}
      item = Work.get_work_item!(ctx.packer_runner, ctx.child)
      assert Work.work_item_ended?(item)
    end

    test "tells nothing while the Work Item has not ended", ctx do
      :ok = Work.subscribe_work_item_ended(ctx.child)

      {:ok, _} =
        Work.commit_work_item(ctx.packer_runner, ctx.child, %{"understanding" => "Ok"})

      settle(ctx)
      refute_received {:work_item_ended, _}
    end
  end

  describe "get_runner_wake/2" do
    test "gives the state, the unread count and whether it ended, and tells of changes", ctx do
      settle(ctx)
      :ok = Work.subscribe_inbox(ctx.supplier, ctx.root)

      assert {:ok, %{state: "in_handoff", unread: 0, ended: false}} =
               Runtime.get_runner_wake(ctx.supplier, ctx.root)

      {:ok, _} =
        Work.commit_work_item(ctx.packer_runner, ctx.child, %{"understanding" => "Ok"})

      settle(ctx)
      assert_receive {:work_item_inbox, _, {:entry, _}}
      assert {:ok, %{unread: 1}} = Runtime.get_runner_wake(ctx.supplier, ctx.root)

      {:ok, _} = Work.commit_work_item(ctx.supplier, ctx.root, %{"understanding" => "Ok"})
      settle(ctx)
      assert_receive {:work_item_inbox, _, {:state, :in_work}}
      assert {:ok, %{state: "in_work"}} = Runtime.get_runner_wake(ctx.supplier, ctx.root)

      {:ok, _} = Work.cancel_work_item(ctx.member, ctx.root, %{"reason" => "Late"})
      settle(ctx)
      assert_receive {:work_item_inbox, _, {:state, :cancelled}}

      assert {:ok, %{state: "cancelled", ended: true}} =
               Runtime.get_runner_wake(ctx.supplier, ctx.root)
    end

    test "is only for the runner of the Work Item", ctx do
      assert {:error, {:forbidden, _}} = Runtime.get_runner_wake(ctx.member, ctx.root)

      assert {:error, {:forbidden, message}} =
               Runtime.get_runner_wake(ctx.packer_runner, ctx.root)

      assert message == "Only the Runner of Work Item #{ctx.root} can read the wake of it."

      assert {:error, :not_found} =
               Runtime.get_runner_wake(ctx.packer_runner, missing_work_item_id())
    end
  end
end
