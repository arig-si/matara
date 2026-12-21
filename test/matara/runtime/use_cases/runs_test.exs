defmodule Matara.Runtime.UseCases.RunsTest do
  use Matara.DataCase, async: true

  import Ecto.Query

  alias Ecto.Query.CastError
  alias Matara.AcceptanceFixtures
  alias Matara.Access.AccessToken
  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Access.Tokens
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.EventStore
  alias Matara.Extensions
  alias Matara.Extensions.Extension
  alias Matara.Ids
  alias Matara.Revisions
  alias Matara.Runtime
  alias Matara.Runtime.EventHandlers.ClearedBlockers
  alias Matara.Runtime.RunStream
  alias Matara.Runtime.Views.CurrentRun
  alias Matara.Runtime.Views.Run
  alias Matara.Runtime.WorkItemRuns
  alias Matara.Work
  alias Matara.Work.Projections
  alias Matara.Work.Views.Blocker
  alias Matara.Work.Views.WorkItem
  alias Matara.WorkSubscribers

  @identifier "com.example.tickets"
  @station_data %{"queues" => ["billing"]}

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    admin = Accounts.scope_for_user(AcceptanceFixtures.user(:admin))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    %{owner: owner, admin: admin, member: member}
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

  defp runner_station(ctx) do
    {:ok, floor} = CrossContext.create_floor(ctx.owner, %{"name" => "Runner reads"})
    {:ok, %{data: [group]}} = Revisions.list_groups(ctx.owner, floor.default_revision_id, %{})

    station = fn attrs ->
      {:ok, station} =
        ByID.create_station(
          ctx.owner,
          floor.default_revision_id,
          Map.put(attrs, "group_id", group.id)
        )

      station
    end

    {:ok, _} =
      Extensions.register(ctx.owner, @identifier, %{"address" => "http://localhost:8000"})

    lead = station.(%{"name" => "lead", "extensions" => %{@identifier => @station_data}})
    _packer = station.(%{"name" => "packer"})

    {:ok, submitted, _version} =
      submit_work_order(ctx.member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Prepare the delivery",
        "budget_nano" => 100
      })

    root = to_string(submitted.root_work_item_id)
    supplier = worker_scope(root)

    {:ok, work_order, _version} =
      create_child_work_item(supplier, root, %{
        "title" => "Packing",
        "request" => "Pack it",
        "budget_nano" => 40,
        "supplier" => "packer"
      })

    [child] = work_order.work_items[submitted.root_work_item_id].child_ids
    child = to_string(child)

    %{
      floor: floor,
      lead: lead,
      work_order_id: submitted.id,
      root: root,
      child: child,
      supplier: supplier,
      packer_runner: worker_scope(child)
    }
  end

  defp runs_tree(ctx) do
    %{owner: owner, member: member} = ctx
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Run tree"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    station = fn name, group_id ->
      {:ok, station} =
        ByID.create_station(owner, floor.default_revision_id, %{
          "group_id" => group_id,
          "name" => name
        })

      station
    end

    {:ok, packing} =
      ByID.create_group(owner, floor.default_revision_id, %{
        "name" => "packing",
        "parent_group_id" => group.id,
        "position" => 1
      })

    lead = station.("lead", group.id)
    {packer, wrapper} = {station.("packer", packing.id), station.("wrapper", packing.id)}

    {:ok, _} =
      ByID.update_group(owner, packing.id, %{
        "root_station_id" => packer.id,
        "position" => 1
      })

    {:ok, submitted, _version} =
      submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Prepare the delivery",
        "budget_nano" => 100
      })

    root = to_string(submitted.root_work_item_id)
    supplier = worker_scope(root)

    {:ok, work_order, _version} =
      create_child_work_item(supplier, root, %{
        "title" => "Packing",
        "request" => "Pack it",
        "budget_nano" => 40,
        "supplier" => "packer"
      })

    child = to_string(hd(work_order.work_items[submitted.root_work_item_id].child_ids))
    packer_runner = worker_scope(child)

    {:ok, work_order, _version} =
      create_child_work_item(packer_runner, child, %{
        "title" => "Wrapping",
        "request" => "Wrap it",
        "budget_nano" => 10,
        "supplier" => "wrapper"
      })

    {:ok, child_id} = Ids.parse_work_item_id(child)
    grandchild = to_string(hd(work_order.work_items[child_id].child_ids))

    subscribers = [
      Projections.Inbox.projection(),
      Matara.Runtime.EventHandlers.RaisedBlockers.event_handler(),
      ClearedBlockers.event_handler()
    ]

    %{
      floor: floor,
      subscribers: subscribers,
      root: root,
      child: child,
      grandchild: grandchild,
      supplier: supplier,
      packer_runner: packer_runner,
      wrapper: worker_scope(grandchild),
      stations: %{lead: lead, packer: packer, wrapper: wrapper}
    }
  end

  defp row(id), do: Repo.get(CurrentRun, id)

  defp settle(ctx), do: WorkSubscribers.run(ctx.subscribers)

  defp runs(ctx) do
    settle(ctx)
    {:ok, %{data: runs}} = Runtime.list_runs(Scope.system(), ctx.floor.id, %{})
    Map.new(runs, &{&1.work_item_id, &1})
  end

  defp desired_state(runs, id), do: Map.take(runs[id].desired_state, ~w(value reason detail))

  defp running, do: %{"value" => "running", "reason" => nil, "detail" => nil}
  defp budget, do: %{"value" => "idle", "reason" => "budget", "detail" => nil}

  defp crash(id, crashes),
    do:
      Runtime.report_state(Scope.system(), id, %{
        "value" => "crashed",
        "crashes" => crashes,
        "run" => 0
      })

  defp report_state(ctx, attrs), do: Runtime.report_state(Scope.system(), ctx.root, attrs)

  defp stream_version(id) do
    {:ok, recorded} = EventStore.read(to_string(id))
    length(recorded)
  end

  defp open_blockers(ctx), do: Repo.all(Blocker.open(where(Blocker, work_item_id: ^ctx.root)))

  defp running(ctx, run),
    do: Runtime.report_state(Scope.system(), ctx.root, %{"value" => "running", "run" => run})

  defp mint_token(ctx, run \\ 1) do
    {:ok, %{id: id, token: raw}} =
      Runtime.mint_runner_token(Scope.system(), ctx.root, %{"run" => run})

    {:ok, token} = Tokens.fetch_by_raw(raw)
    assert token.id == id
    token
  end

  defp unknown_item_principal,
    do: %Principal{kind: "runner", id: to_string(Ids.new_work_item_id())}

  defp cancel(ctx) do
    {:ok, _, _version} = cancel_work_item(ctx.member, ctx.root, %{"reason" => "Late"})
  end

  defp accept(ctx) do
    supplier = worker_scope(ctx.root)
    {:ok, _, _version} = commit_work_item(supplier, ctx.root, %{"understanding" => "I will"})
    {:ok, _, _version} = return_work_item(supplier, ctx.root, %{"result" => "Delivered"})
    {:ok, _, _version} = accept_work_item(ctx.member, ctx.root, %{})
  end

  defp ended_ago(ctx, seconds) do
    ended_at = DateTime.shift(DateTime.utc_now(), second: -seconds)

    {1, _} =
      Repo.update_all(from(item in WorkItem, where: item.id == ^ctx.root),
        set: [ended_at: ended_at]
      )
  end

  defp version(work_order) do
    {:ok, recorded} = EventStore.read(to_string(work_order.id))
    length(recorded)
  end

  describe "fetch_runner_station/2" do
    setup :runner_station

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
        submit_work_order(ctx.member, %{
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
    setup :runner_station

    test "hides the other Stations' configuration", ctx do
      assert {:ok, [peer]} = Runtime.list_runner_handoff_destinations(ctx.supplier, ctx.root)

      assert peer.name == "packer"
      for key <- [:prompt, :setup, :extensions, :mcp_servers], do: refute(Map.has_key?(peer, key))
    end
  end

  describe "fetch_runner_revision/2" do
    setup :runner_station

    test "gives the Revision of the Runner's Station", ctx do
      assert {:ok, revision} = Runtime.fetch_runner_revision(ctx.supplier, ctx.root)
      assert revision.id == ctx.floor.default_revision_id
    end
  end

  describe "fetch_runner_floor/2" do
    setup :runner_station

    test "gives the Floor of the Runner's Station", ctx do
      assert {:ok, %{id: floor_id, name: "Runner reads"}} =
               Runtime.fetch_runner_floor(ctx.supplier, ctx.root)

      assert floor_id == ctx.floor.id
    end
  end

  describe "fetch_runner_setup/2" do
    setup :runner_station

    test "gives the Station's setup without its MCP servers", ctx do
      assert {:ok, setup} = Runtime.fetch_runner_setup(ctx.supplier, ctx.root)
      refute Map.has_key?(setup, :mcp_servers)
    end
  end

  describe "extension_for_runner/3" do
    setup :runner_station

    test "gives the extension with its context and the Runtime's current Run", ctx do
      {:ok, _token} = Runtime.mint_runner_token(Scope.system(), ctx.root, %{"run" => 1})

      assert {:ok, %{context: context, station_data: @station_data}} =
               Runtime.extension_for_runner(ctx.supplier, ctx.root, @identifier)

      assert %{
               "floor_name" => "Runner reads",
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

      {:ok, _, _version} = cancel_work_item(ctx.member, ctx.root, %{"reason" => "Late"})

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

  describe "report_heartbeat/3" do
    test "keeps the heartbeat in the Work Item's row and appends no event", ctx do
      before = version(ctx.work_order)

      assert {:ok, %CurrentRun{heard: %{"run" => 0, "at" => at}}} =
               Runtime.report_heartbeat(Scope.system(), ctx.root, %{"run" => 0})

      assert {:ok, _at, 0} = DateTime.from_iso8601(at)
      assert version(ctx.work_order) == before
    end

    test "refuses a heartbeat of an earlier Run", ctx do
      assert {:ok, _} = running(ctx, 2)

      assert {:error, :conflict} =
               Runtime.report_heartbeat(Scope.system(), ctx.root, %{"run" => 1})

      assert %{heard: nil} = row(ctx.root)

      assert {:ok, %{heard: %{"run" => 3}}} =
               Runtime.report_heartbeat(Scope.system(), ctx.root, %{"run" => 3})
    end

    test "needs a valid report", ctx do
      assert_raise CastError, fn ->
        Runtime.report_heartbeat(Scope.system(), "nope", %{"run" => 0})
      end

      assert {:error, %Ecto.Changeset{}} = Runtime.report_heartbeat(Scope.system(), ctx.root, %{})
      assert row(ctx.root) == nil
    end

    test "leaves an ended Work Item as it was", ctx do
      assert {:ok, _, _version} =
               cancel_work_item(ctx.member, ctx.root, %{"reason" => "Late"})

      assert {:ok, %CurrentRun{heard: nil}} =
               Runtime.report_heartbeat(Scope.system(), ctx.root, %{"run" => 0})

      assert row(ctx.root) == nil
    end
  end

  describe "list_runs/3" do
    setup :runs_tree

    test "lists the Runs of a Floor with their desired state and state", ctx do
      {:ok, _} =
        Runtime.report_state(Scope.system(), ctx.child, %{"value" => "running", "run" => 0})

      runs = runs(ctx)

      assert runs |> Map.keys() |> Enum.sort() == Enum.sort([ctx.root, ctx.child, ctx.grandchild])

      assert %Run{
               station_id: station_id,
               desired_state: %{"value" => "running", "run" => 0, "since" => since},
               state: %{"value" => "running", "run" => 0}
             } = runs[ctx.child]

      assert station_id == ctx.stations.packer.id
      assert {:ok, _at, 0} = DateTime.from_iso8601(since)
      assert runs[ctx.root].state == nil

      {:ok, other} = CrossContext.create_floor(ctx.owner, %{"name" => "Elsewhere"})

      assert {:ok, %{data: [], next_after: nil}} =
               Runtime.list_runs(Scope.system(), other.id, %{})
    end

    test "pages the Runs by Work Item", ctx do
      settle(ctx)
      ids = Enum.sort([ctx.root, ctx.child, ctx.grandchild])

      assert {:ok, %{data: [first, second], next_after: after_id}} =
               Runtime.list_runs(Scope.system(), ctx.floor.id, %{"limit" => 2})

      assert {:ok, %{data: [third], next_after: nil}} =
               Runtime.list_runs(Scope.system(), ctx.floor.id, %{
                 "limit" => 2,
                 "after" => after_id
               })

      assert Enum.map([first, second, third], & &1.work_item_id) == ids
    end

    test "lists the Runs only of a Floor that exists" do
      assert {:error, :not_found} = Runtime.list_runs(Scope.system(), Ecto.UUID.generate(), %{})
    end

    test "a paused Work Item holds only its own runner", ctx do
      {:ok, _, _version} =
        commit_work_item(ctx.packer_runner, ctx.child, %{"understanding" => "OK"})

      {:ok, _, _version} = report_spend(ctx.packer_runner, ctx.child, %{"amount_nano" => 40})
      runs = runs(ctx)

      assert desired_state(runs, ctx.child) == budget()
      assert desired_state(runs, ctx.grandchild) == running()
      assert desired_state(runs, ctx.root) == running()

      {:ok, _} =
        Runtime.report_state(Scope.system(), ctx.grandchild, %{"value" => "running", "run" => 0})

      {:ok, _, _version} =
        cancel_work_item(ctx.packer_runner, ctx.grandchild, %{"reason" => "Not needed"})

      runs = runs(ctx)
      assert runs[ctx.grandchild].desired_state["value"] == "stopped"

      {:ok, _, _version} = change_budget(ctx.supplier, ctx.child, %{"delta_nano" => 10})
      assert desired_state(runs(ctx), ctx.child) == running()
    end

    test "a blocked runner's Run is desired idle and its customer is told, until a retry", ctx do
      {:ok, _} = post_ask(ctx.packer_runner, ctx.child, %{"text" => "Which box?", "wait" => true})
      for crashes <- 1..3, do: {:ok, _} = crash(ctx.child, crashes)
      runs = runs(ctx)

      assert desired_state(runs, ctx.child) == %{
               "value" => "idle",
               "reason" => "held_crashes",
               "detail" => "crashed 3 times in a row"
             }

      assert {:ok, %{entries: [ask, blocked]}} = Work.list_unread_entries(ctx.supplier, ctx.root)
      assert ask.text =~ "Which box?"

      assert blocked.text =~
               "The Worker of Work Item #{ctx.child} is blocked (crashes), and it raised a Blocker"

      {:ok, _, _version} = Runtime.retry_runner(ctx.owner, ctx.child, %{"reason" => "Fixed"})

      assert desired_state(runs(ctx), ctx.child) == running()

      {:ok, _} = Work.mark_entries_read(ctx.supplier, ctx.root, blocked.position)
      assert {:ok, %{entries: []}} = Work.list_unread_entries(ctx.supplier, ctx.root)
    end
  end

  describe "get_current_run!/2" do
    test "derives the current Run of a Work Item", ctx do
      item = ctx.root
      {:ok, _} = Runtime.report_state(Scope.system(), item, %{"value" => "running", "run" => 1})

      assert %CurrentRun{run: 1, not_responding: nil, setup_output: nil} =
               Runtime.get_current_run!(ctx.owner, item)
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
      {:ok, _} = Runtime.report_state(Scope.system(), item, %{"value" => "running", "run" => 1})

      assert {:ok, %{data: [%CurrentRun{id: id, run: 1}], next_after: nil}} =
               Runtime.list_current_runs(ctx.owner, ctx.work_order.id, %{})

      assert to_string(id) == item
    end
  end

  describe "park_runner/2" do
    test "marks the runner parked in its Run until it asks for anything", ctx do
      assert {:ok, %{parked: %{"run" => 0, "since" => since}} = parked} =
               Runtime.park_runner(Scope.system(), ctx.root)

      assert CurrentRun.parked_since(parked) == since

      assert {:ok, %{parked: %{"since" => ^since}}} =
               Runtime.park_runner(Scope.system(), ctx.root)

      assert {:ok, moved_on} = running(ctx, 1)
      assert CurrentRun.parked_since(moved_on) == nil

      assert {:ok, %{parked: %{"run" => 1}}} = Runtime.park_runner(Scope.system(), ctx.root)
    end

    test "leaves an ended Work Item unparked", ctx do
      assert {:ok, _, _version} =
               cancel_work_item(ctx.member, ctx.root, %{"reason" => "Late"})

      assert {:ok, %{parked: nil}} = Runtime.park_runner(Scope.system(), ctx.root)
    end
  end

  describe "clear_parked/2" do
    test "clears the parked runner", ctx do
      assert {:ok, _} = Runtime.park_runner(Scope.system(), ctx.root)
      assert {:ok, %{parked: nil}} = Runtime.clear_parked(Scope.system(), ctx.root)
      assert {:ok, %{parked: nil}} = Runtime.clear_parked(Scope.system(), ctx.root)
    end

    test "keeps a paused Work Item's runner parked", ctx do
      assert {:ok, _} = Runtime.park_runner(Scope.system(), ctx.root)
      Repo.update_all(where(WorkItem, id: ^ctx.root), set: [state: "paused"])

      assert {:ok, %{parked: %{"run" => 0}}} = Runtime.clear_parked(Scope.system(), ctx.root)
    end
  end

  describe "report_state/3" do
    test "keeps when the Run started running", ctx do
      before = version(ctx.work_order)

      assert {:ok, %{run: 1, state: %{"value" => "running", "since" => since} = actual}} =
               running(ctx, 1)

      assert %{"run" => 1, "crashes" => 0, "waiting_for" => nil, "reason" => nil} = actual

      assert {:ok, %{state: %{"since" => ^since, "crashes" => 2}}} =
               Runtime.report_state(Scope.system(), ctx.root, %{
                 "value" => "running",
                 "run" => 1,
                 "crashes" => 2
               })

      assert {:ok, %{state: %{"since" => ^since, "crashes" => 2, "run" => 1}}} =
               Runtime.report_state(Scope.system(), ctx.root, %{"value" => "running"})

      assert {:ok, %{run: 2, state: %{"since" => later}}} = running(ctx, 2)
      assert later != since

      assert {:ok, %{state: %{"value" => "image_incompatible", "reason" => "Too old"}}} =
               Runtime.report_state(Scope.system(), ctx.root, %{
                 "value" => "image_incompatible",
                 "run" => 2,
                 "reason" => " Too old "
               })

      assert version(ctx.work_order) == before
    end

    test "refuses a report of an earlier Run", ctx do
      assert {:ok, _} = running(ctx, 3)
      assert {:error, :conflict} = running(ctx, 2)
      assert %{run: 3} = row(ctx.root)
    end

    test "keeps a minted Run when a report has none", ctx do
      {:ok, _token} = Runtime.mint_runner_token(Scope.system(), ctx.root, %{"run" => 2})

      assert {:ok, %{run: 2}} =
               Runtime.report_state(Scope.system(), ctx.root, %{"value" => "running"})

      assert {:error, :conflict} = running(ctx, 1)
    end

    test "needs a positive Run and a bounded reason for an image rejection", ctx do
      report = %{"value" => "image_incompatible", "run" => 3, "reason" => "Too old"}

      for {field, attrs} <- [
            {:run, Map.delete(report, "run")},
            {:run, %{report | "run" => 0}},
            {:run, %{report | "run" => "3"}},
            {:reason, Map.delete(report, "reason")},
            {:reason, %{report | "reason" => " \n"}},
            {:reason, %{report | "reason" => String.duplicate("é", 2_001)}},
            {:waiting_for, Map.put(report, "waiting_for", nil)},
            {:crashes, Map.put(report, "crashes", 0)}
          ] do
        assert {:error, changeset} = Runtime.report_state(Scope.system(), ctx.root, attrs)
        assert Map.has_key?(errors_on(changeset), field)
      end
    end

    test "repeats an identical image rejection without a new event", ctx do
      report = %{"value" => "image_incompatible", "run" => 1, "reason" => "Too old"}
      assert {:ok, first} = Runtime.report_state(Scope.system(), ctx.root, report)
      before = version(ctx.work_order)

      assert {:ok, ^first} = Runtime.report_state(Scope.system(), ctx.root, report)
      assert version(ctx.work_order) == before
    end

    test "needs a Work Item and a valid report", ctx do
      assert_raise CastError, fn ->
        Runtime.report_state(Scope.system(), "nope", %{"value" => "running"})
      end

      assert {:error, %Ecto.Changeset{} = changeset} =
               Runtime.report_state(Scope.system(), ctx.root, %{"value" => "waiting"})

      assert %{waiting_for: [_]} = errors_on(changeset)
    end
  end

  describe "report_session/3" do
    test "keeps the session status and since when it is reported again", ctx do
      report = %{"status" => "working", "run" => 0, "turn" => 1}

      assert {:ok, %{session: %{"status" => "working", "turn" => 1, "since" => since}}} =
               Runtime.report_session(Scope.system(), ctx.root, report)

      assert {:ok, %{session: %{"since" => ^since}}} =
               Runtime.report_session(Scope.system(), ctx.root, report)

      assert {:ok, %{session: %{"turn" => 2, "since" => later}}} =
               Runtime.report_session(Scope.system(), ctx.root, %{report | "turn" => 2})

      assert later != since
    end

    test "keeps the setup output of a runner that gave up", ctx do
      assert {:ok, runner} =
               Runtime.report_session(Scope.system(), ctx.root, %{
                 "status" => "gave_up",
                 "run" => 0,
                 "reason" => "Setup failed",
                 "setup_output" => "npm ERR!"
               })

      assert Runtime.setup_output(runner) == "npm ERR!"
      refute runner.setup_output_ciphertext =~ "npm"

      assert {:ok, runner} =
               Runtime.report_session(Scope.system(), ctx.root, %{"status" => "idle", "run" => 0})

      assert Runtime.setup_output(runner) == nil
    end

    test "refuses a report of an earlier Run", ctx do
      assert {:ok, _} = running(ctx, 2)

      assert {:error, :conflict} =
               Runtime.report_session(Scope.system(), ctx.root, %{"status" => "idle", "run" => 1})
    end

    test "needs a valid report", ctx do
      report = %{"status" => "idle", "run" => 0}

      assert {:error, %Ecto.Changeset{} = changeset} =
               Runtime.report_session(
                 Scope.system(),
                 ctx.root,
                 Map.put(report, "setup_output", "x")
               )

      assert %{setup_output: [_]} = errors_on(changeset)
      assert row(ctx.root) == nil
    end
  end

  describe "setup_output/1" do
    test "reads a setup output that cannot be decrypted as nil", ctx do
      assert {:ok, runner} =
               Runtime.report_session(Scope.system(), ctx.root, %{
                 "status" => "gave_up",
                 "run" => 0,
                 "reason" => "Setup failed",
                 "setup_output" => "npm ERR!"
               })

      assert Runtime.setup_output(%{runner | setup_output_ciphertext: "corrupt"}) == nil
    end
  end

  describe "retry_runner/3" do
    setup :assigned_work_order

    test "a retry after an incompatible image clears the Blocker and starts a new Run", ctx do
      assert {:ok, %CurrentRun{blocker: %{"reason" => "image_incompatible"}}} =
               report_state(ctx, %{
                 "value" => "image_incompatible",
                 "run" => 1,
                 "reason" => "no arm64"
               })

      settle(ctx)

      assert {:error, {:forbidden, _}} =
               Runtime.retry_runner(stranger_scope(ctx.root), ctx.root, %{})

      assert {:ok, _, _version} =
               Runtime.retry_runner(ctx.member, ctx.root, %{"reason" => "Rebuilt the image"})

      settle(ctx)

      assert open_blockers(ctx) == []
      assert %CurrentRun{blocker: nil, run: 2} = row(ctx.root)

      version = stream_version(ctx.root)

      WorkSubscribers.run([ClearedBlockers.event_handler()])
      assert stream_version(ctx.root) == version

      assert %WorkItemRuns{blocker: nil, run: 2} =
               RunStream.rebuild(ctx.work_order.root_work_item_id)

      assert {:error, :conflict} =
               Runtime.report_heartbeat(Scope.system(), ctx.root, %{"run" => 1})

      assert {:error, {:rule, "Work Item #{ctx.root} has no Blocker from the Runtime to retry."}} ==
               Runtime.retry_runner(ctx.owner, ctx.root, %{})
    end

    test "a retry after a runner gave up starts a new Run that reports of the old one cannot change",
         ctx do
      report = %{"status" => "gave_up", "reason" => "stuck", "run" => 1}
      assert {:ok, _} = running(ctx, 1)
      assert {:ok, _} = Runtime.report_session(Scope.system(), ctx.root, report)
      settle(ctx)

      assert {:ok, _, _version} = Runtime.retry_runner(ctx.member, ctx.root, %{})
      settle(ctx)

      assert %CurrentRun{blocker: nil, run: 2, state: %{"run" => 1}, session: %{"run" => 1}} =
               retried = row(ctx.root)

      assert {:error, :conflict} = Runtime.report_session(Scope.system(), ctx.root, report)
      assert {:error, :conflict} = running(ctx, 1)

      assert {:error, :conflict} =
               Runtime.report_heartbeat(Scope.system(), ctx.root, %{"run" => 1})

      settle(ctx)
      assert row(ctx.root) == retried
      assert open_blockers(ctx) == []
    end
  end

  describe "mint_runner_token/3" do
    test "issues credentials without assigning a Worker", ctx do
      before = version(ctx.work_order)

      assert %AccessToken{principal: principal} = mint_token(ctx, 3)
      assert principal == %Principal{kind: "runner", id: ctx.root}
      assert version(ctx.work_order) == before
      assert is_nil(Repo.get!(WorkItem, ctx.root).worker)
    end

    test "revokes earlier tokens in the background", ctx do
      old = mint_token(ctx, 3)
      Tokens.subscribe(old.id)
      new = mint_token(ctx, 3)

      assert {:ok, _} = Tokens.fetch(old.id)
      assert %{success: 2} = Oban.drain_queue(queue: :default, with_safety: false)
      assert_receive :token_revoked
      assert {:error, :not_found} = Tokens.fetch(old.id)
      assert {:ok, _} = Tokens.fetch(new.id)
    end

    test "refuses a late mint for an earlier Run and keeps the later Worker", ctx do
      worker_scope(ctx.root)
      mint_token(ctx, 4)
      before = version(ctx.work_order)
      tokens = Repo.aggregate(AccessToken, :count)

      assert {:error, :conflict} =
               Runtime.mint_runner_token(Scope.system(), ctx.root, %{"run" => 3})

      assert Repo.get!(WorkItem, ctx.root).worker == "runner:#{ctx.root}"
      assert version(ctx.work_order) == before
      assert Repo.aggregate(AccessToken, :count) == tokens
    end

    test "needs a Work Item and a positive Run", ctx do
      assert {:error, :not_found} =
               Runtime.mint_runner_token(
                 Scope.system(),
                 to_string(Ids.new_work_item_id()),
                 %{"run" => 1}
               )

      assert_raise CastError, fn ->
        Runtime.mint_runner_token(Scope.system(), "nope", %{"run" => 1})
      end

      for attrs <- [%{}, %{"run" => 0}] do
        assert {:error, %Ecto.Changeset{}} =
                 Runtime.mint_runner_token(Scope.system(), ctx.root, attrs)
      end
    end

    test "refuses a cancelled Work Item", ctx do
      cancel(ctx)

      assert {:error, {:rule, message}} =
               Runtime.mint_runner_token(Scope.system(), ctx.root, %{"run" => 1})

      assert message =~ "#{ctx.root} is stopped."
    end

    test "refuses an accepted Work Item", ctx do
      accept(ctx)

      assert {:error, {:rule, message}} =
               Runtime.mint_runner_token(Scope.system(), ctx.root, %{"run" => 1})

      assert message =~ "#{ctx.root} is stopped."
    end
  end

  describe "revoke_runner_token/2" do
    test "lets an admin revoke the token, tells its subscribers and appends no event", ctx do
      token = mint_token(ctx)
      before = version(ctx.work_order)
      :ok = Tokens.subscribe(token.id)

      assert {:ok, %{id: id}} = Runtime.revoke_runner_token(ctx.admin, token)
      assert id == token.id
      assert {:error, :not_found} = Tokens.fetch(token.id)
      assert_receive :token_revoked
      assert version(ctx.work_order) == before
      assert {:error, :not_found} = Runtime.revoke_runner_token(ctx.admin, token)
    end

    test "lets an owner revoke the token", ctx do
      assert {:ok, _} = Runtime.revoke_runner_token(ctx.owner, mint_token(ctx))
    end

    test "is only for an admin", ctx do
      token = mint_token(ctx)

      assert {:error, {:forbidden, "Only an owner or an admin can revoke a Runner token."}} =
               Runtime.revoke_runner_token(ctx.member, token)

      assert {:ok, _} = Tokens.fetch(token.id)
    end

    test "leaves a token of no Work Item of this side", ctx do
      {:ok, token} = Tokens.create(%AccessToken{principal: unknown_item_principal()})

      assert {:error, :not_found} = Runtime.revoke_runner_token(ctx.admin, token)
      assert {:ok, _} = Tokens.fetch(token.id)
    end
  end

  describe "authenticate_runner_token/1" do
    test "gives the runner's scope for its Work Item and appends no event", ctx do
      token = mint_token(ctx, 2)
      before = version(ctx.work_order)

      assert Runtime.authenticate_runner_token(token) ==
               {:ok,
                %Scope{
                  kind: :runner,
                  subject_id: ctx.root,
                  token_id: token.id,
                  principal: %Principal{kind: "runner", id: ctx.root}
                }}

      assert version(ctx.work_order) == before
    end

    test "gives a scope that acts as the Work Item's supplier", ctx do
      worker_scope(ctx.root)
      {:ok, scope} = Runtime.authenticate_runner_token(mint_token(ctx))

      assert {:ok, _, _version} =
               commit_work_item(scope, ctx.root, %{"understanding" => "I will"})
    end

    test "accepts the token for one hour after the Work Item was cancelled", ctx do
      token = mint_token(ctx)
      cancel(ctx)

      assert {:ok, %Scope{}} = Runtime.authenticate_runner_token(token)
      ended_ago(ctx, 3590)
      assert {:ok, %Scope{}} = Runtime.authenticate_runner_token(token)
      ended_ago(ctx, 3600)
      assert {:error, :work_item_ended} = Runtime.authenticate_runner_token(token)
    end

    test "accepts the token for one hour after the Work Item was accepted", ctx do
      token = mint_token(ctx)
      accept(ctx)

      assert {:ok, %Scope{}} = Runtime.authenticate_runner_token(token)
      assert %{ended_at: %DateTime{}} = Repo.get!(WorkItem, ctx.root)
      ended_ago(ctx, 3600)
      assert {:error, :work_item_ended} = Runtime.authenticate_runner_token(token)
    end

    test "refuses a token of no Work Item of this side" do
      {:ok, token} = Tokens.create(%AccessToken{principal: unknown_item_principal()})
      assert {:error, :not_found} = Runtime.authenticate_runner_token(token)
    end
  end
end
