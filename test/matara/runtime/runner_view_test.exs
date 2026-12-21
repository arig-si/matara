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
  alias Matara.Extensions
  alias Matara.Extensions.Extension
  alias Matara.Revisions
  alias Matara.Runtime
  alias Matara.Work
  alias Matara.Work.Projections
  alias Matara.Work.Views.WorkItem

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

    {:ok, submitted, _version} =
      Work.submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Prepare the delivery",
        "acceptance" => "It is delivered",
        "budget_nano" => 100
      })

    root = to_string(submitted.root_work_item_id)
    supplier = worker_scope(root)

    {:ok, work_order, _version} =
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

    start_supervised!(EventStore.subscriber_spec(projection, callers: [self()]))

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
      packer_runner: worker_scope(child)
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

  describe "Work.fetch_worker_view/2" do
    test "gives a root Work Item's runner its view, naming the Work Order's customer", ctx do
      {:ok, _, _version} =
        Work.commit_work_item(ctx.packer_runner, ctx.child, %{"understanding" => "Ok"})

      {:ok, _, _version} = Work.report_spend(ctx.supplier, ctx.root, %{"amount_nano" => 7})

      settle(ctx)

      assert {:ok, view} = Work.fetch_worker_view(ctx.supplier, ctx.root)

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
      assert {:ok, view} = Work.fetch_worker_view(ctx.packer_runner, ctx.child)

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
      assert {:error, {:forbidden, _}} = Work.fetch_worker_view(ctx.member, ctx.root)

      assert {:error, :not_found} = Work.fetch_worker_view(ctx.packer_runner, ctx.root)

      assert {:error, :not_found} =
               Work.fetch_worker_view(ctx.packer_runner, missing_work_item_id())

      assert {:error, :not_found} = Work.fetch_worker_view(stranger_scope(ctx.root), ctx.root)
    end
  end

  describe "fetch_runner_station/2" do
    test "gives the Runner's Station with its setup and MCP server names only", ctx do
      assert {:ok, station} = Runtime.fetch_runner_station(ctx.supplier, ctx.root)

      assert station.id == ctx.lead.id
      assert station.mcp_server_names == []
      assert Map.has_key?(station, :setup)
    end

    test "refuses a Station with stored unsupported harness settings", ctx do
      {:ok, floor} = CrossContext.create_floor(ctx.owner, %{"name" => "Runner profiles"})
      {:ok, %{data: [group]}} = Revisions.list_groups(ctx.owner, floor.default_revision_id, %{})

      {:ok, station} =
        ByID.create_station(ctx.owner, floor.default_revision_id, %{
          "group_id" => group.id,
          "name" => "lead",
          "profiles" => [
            %{
              "name" => "codex",
              "harness" => "codex",
              "model" => "example",
              "when" => "By default",
              "recommended" => true
            }
          ]
        })

      {:ok, submitted, _version} =
        Work.submit_work_order(ctx.member, %{
          "floor_id" => floor.id,
          "title" => "Launch",
          "request" => "Run the task.",
          "budget_nano" => 100
        })

      root = to_string(submitted.root_work_item_id)
      unsupported_settings_fixture(station.id)

      assert {:error, _} = Runtime.fetch_runner_station(worker_scope(root), root)
    end
  end

  describe "list_runner_handoff_destinations/2" do
    test "hides the other Stations' configuration", ctx do
      assert {:ok, [peer]} = Runtime.list_runner_handoff_destinations(ctx.supplier, ctx.root)

      assert peer.name == "packer"
      for key <- [:prompt, :setup, :extensions, :mcp_servers], do: refute(Map.has_key?(peer, key))
    end
  end

  describe "fetch_runner_revision/2 and fetch_runner_floor/2" do
    test "give the Revision and the Floor of the Runner's Station", ctx do
      assert {:ok, revision} = Runtime.fetch_runner_revision(ctx.supplier, ctx.root)
      assert revision.id == ctx.floor.default_revision_id

      assert {:ok, %{id: floor_id, name: "Runner view"}} =
               Runtime.fetch_runner_floor(ctx.supplier, ctx.root)

      assert floor_id == ctx.floor.id
    end
  end

  describe "fetch_runner_setup/2" do
    test "gives the Station's setup without its MCP servers", ctx do
      assert {:ok, setup} = Runtime.fetch_runner_setup(ctx.supplier, ctx.root)
      refute Map.has_key?(setup, :mcp_servers)
    end
  end

  describe "extension_for_runner/3" do
    test "gives the extension with its context and the Runtime's current Run", ctx do
      {:ok, _token} = Runtime.mint_runner_token(Scope.system(), ctx.root, %{"run" => 1})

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

    test "refuses an undeclared extension and an ended Work Item", ctx do
      assert {:error, :undeclared_extension} =
               Runtime.extension_for_runner(ctx.packer_runner, ctx.child, @identifier)

      {:ok, _, _version} = Work.cancel_work_item(ctx.member, ctx.root, %{"reason" => "Late"})

      assert {:error, :item_ended} =
               Runtime.extension_for_runner(ctx.supplier, ctx.root, @identifier)
    end

    test "uses the pinned Station, the current Floor and the current registration", ctx do
      {:ok, fork} = Revisions.fork_revision(ctx.owner, ctx.floor.default_revision_id)
      {:ok, %{data: forked}} = Revisions.list_stations(ctx.owner, fork.id, %{})
      lead = Enum.find(forked, &(&1.name == "lead"))
      {:ok, _} = ByID.update_station(ctx.owner, lead.id, %{"extensions" => %{}})

      {:ok, _} =
        CrossContext.update_floor(ctx.owner, ctx.floor, %{
          "name" => "Renamed",
          "default_revision_id" => fork.id
        })

      address = "https://new.example/path"
      {:ok, %{key: key}} = Extensions.register(ctx.owner, @identifier, %{"address" => address})
      {:ok, _token} = Runtime.mint_runner_token(Scope.system(), ctx.root, %{"run" => 2})

      assert {:ok, %{address: ^address, key: ^key, station_data: @station_data, context: context}} =
               Runtime.extension_for_runner(ctx.supplier, ctx.root, @identifier)

      assert %{"floor_name" => "Renamed", "revision_number" => 1, "run" => 2} = context
    end

    test "refuses an unavailable and an unregistered extension", ctx do
      Repo.update_all(Extension, set: [ciphertext: "corrupt"])

      assert {:error, :extension_unavailable} =
               Runtime.extension_for_runner(ctx.supplier, ctx.root, @identifier)

      {:ok, _} =
        Extensions.delete_extension(ctx.owner, Extensions.get_extension!(ctx.owner, @identifier))

      assert {:error, :unregistered_extension} =
               Runtime.extension_for_runner(ctx.supplier, ctx.root, @identifier)
    end

    test "refuses a Work Item that does not exist", ctx do
      assert {:error, :not_found} =
               Runtime.extension_for_runner(ctx.supplier, missing_work_item_id(), @identifier)
    end
  end

  describe "refresh_scope/1 for a runner" do
    setup ctx do
      {:ok, %{token: raw}} = Runtime.mint_runner_token(Scope.system(), ctx.root, %{"run" => 2})
      {:ok, token} = Tokens.fetch_by_raw(raw)
      {:ok, scope} = Runtime.authenticate_runner_token(token)
      %{scope: scope, token: token}
    end

    test "gives the scope again while the Work Item has not ended", ctx do
      assert CrossContext.refresh_scope(ctx.scope) == {:ok, ctx.scope}
    end

    test "keeps the scope valid for one hour after the Work Item ended", ctx do
      {:ok, _, _version} = Work.cancel_work_item(ctx.member, ctx.root, %{"reason" => "Late"})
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
      assert {:error, :not_found} = CrossContext.refresh_scope(ctx.scope)
    end
  end

  describe "work_item_ended?/1 and subscribe_work_item_ended/1" do
    test "tells the subscriber when the Work Item ends", ctx do
      :ok = Work.subscribe_work_item_ended(ctx.child)
      item = Work.get_work_item!(ctx.packer_runner, ctx.child)
      refute Work.work_item_ended?(item)

      {:ok, _, _version} = Work.cancel_work_item(ctx.supplier, ctx.child, %{"reason" => "Late"})
      settle(ctx)

      child = ctx.child
      assert_receive {:work_item_ended, ^child}
      item = Work.get_work_item!(ctx.packer_runner, ctx.child)
      assert Work.work_item_ended?(item)
    end

    test "tells nothing while the Work Item has not ended", ctx do
      :ok = Work.subscribe_work_item_ended(ctx.child)

      {:ok, _, _version} =
        Work.commit_work_item(ctx.packer_runner, ctx.child, %{"understanding" => "Ok"})

      settle(ctx)
      refute_received {:work_item_ended, _}
    end
  end

  describe "fetch_worker_wake/2" do
    test "gives the state, the unread count and whether it ended, and tells of changes", ctx do
      settle(ctx)
      :ok = Work.subscribe_inbox(ctx.supplier, ctx.root)

      assert {:ok, %{state: "in_handoff", unread: 0, ended: false}} =
               Work.fetch_worker_wake(ctx.supplier, ctx.root)

      {:ok, _, _version} =
        Work.commit_work_item(ctx.packer_runner, ctx.child, %{"understanding" => "Ok"})

      settle(ctx)
      assert_receive {:work_item_inbox, _}
      assert {:ok, %{unread: 1}} = Work.fetch_worker_wake(ctx.supplier, ctx.root)

      {:ok, _, _version} =
        Work.commit_work_item(ctx.supplier, ctx.root, %{"understanding" => "Ok"})

      settle(ctx)
      assert_receive {:work_item_inbox, _}
      assert {:ok, %{state: "in_work"}} = Work.fetch_worker_wake(ctx.supplier, ctx.root)

      {:ok, _, _version} = Work.cancel_work_item(ctx.member, ctx.root, %{"reason" => "Late"})
      settle(ctx)
      assert_receive {:work_item_inbox, _}

      assert {:ok, %{state: "cancelled", ended: true}} =
               Work.fetch_worker_wake(ctx.supplier, ctx.root)
    end

    test "is only for the runner of the Work Item", ctx do
      assert {:error, {:forbidden, _}} = Work.fetch_worker_wake(ctx.member, ctx.root)

      assert {:error, :not_found} = Work.fetch_worker_wake(ctx.packer_runner, ctx.root)

      assert {:error, :not_found} =
               Work.fetch_worker_wake(ctx.packer_runner, missing_work_item_id())
    end
  end
end
