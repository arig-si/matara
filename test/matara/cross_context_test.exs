defmodule Matara.CrossContextTest do
  use Matara.DataCase, async: true

  import Ecto.Query
  import Matara.AcceptanceFixtures, only: [user: 1]
  import Matara.ByID, only: [rename_floor: 3]
  import Matara.CrossContext, only: [create_floor: 2]
  import Matara.FloorsFixtures

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Environment
  alias Matara.EventStore
  alias Matara.Files
  alias Matara.Floors
  alias Matara.Floors.Floor
  alias Matara.Floors.UseCases.Files, as: FloorsFiles
  alias Matara.Ids
  alias Matara.Planning
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Revisions.Revision
  alias Matara.Revisions.StationGroup
  alias Matara.Work
  alias Matara.Work.Events.Attachment
  alias Matara.Work.Events.WorkItemReturned
  alias Matara.Work.History
  alias Matara.Work.Projections
  alias Matara.Work.Text
  alias Matara.Work.Views
  alias Matara.Work.Views.WorkOrderHistoryEntry
  alias Matara.WorkSubscribers

  defp floor_scope(_ctx) do
    %{scope: Accounts.scope_for_user(user(:owner))}
  end

  describe "create_floor/2 and update_floor/3" do
    setup :floor_scope

    test "creating a Floor creates Revision 1 with its top Station Group as the default", %{
      scope: scope
    } do
      assert {:ok, floor} = create_floor(scope, %{"name" => "Release", "top_group_name" => "ops"})

      assert %{name: "Release", top_group_name: "ops"} = floor

      assert %Revision{floor_id: floor_id, number: 1} =
               Repo.get!(Revision, floor.default_revision_id)

      assert floor_id == floor.id

      assert [%StationGroup{name: "ops", parent_group_id: nil}] =
               Repo.all(
                 from g in StationGroup, where: g.revision_id == ^floor.default_revision_id
               )
    end

    test "a user who is not an admin cannot create a Floor and nothing is left behind" do
      member = Accounts.scope_for_user(user(:member))

      assert {:error, :forbidden} = create_floor(member, %{"name" => "Nope"})
      assert Repo.aggregate(Floor, :count) == 0
      assert Repo.aggregate(Revision, :count) == 0
    end

    test "an invalid Floor creates no Revision", %{scope: scope} do
      assert {:error, %Ecto.Changeset{}} = create_floor(scope, %{"name" => ""})
      assert Repo.aggregate(Revision, :count) == 0
    end

    test "renaming a Floor keeps its default Revision", %{scope: scope} do
      {:ok, floor} = create_floor(scope, %{"name" => "Before"})

      assert {:ok, %{name: "After"} = renamed} =
               rename_floor(scope, floor.id, %{"name" => "After"})

      assert renamed.default_revision_id == floor.default_revision_id
    end

    test "a default Revision without a top Root Station is refused", %{scope: scope} do
      {:ok, floor} = create_floor(scope, %{"name" => "Rootless"})

      assert {:error, changeset} =
               rename_floor(scope, floor.id, %{"default_revision_id" => floor.default_revision_id})

      assert %{
               default_revision_id: [
                 "has a group without a Root Station"
               ]
             } = errors_on(changeset)

      assert %{name: "Rootless"} = Floors.get_floor!(scope, floor.id)
    end

    test "a Revision of another Floor is a changeset error on the default Revision", %{
      scope: scope
    } do
      {:ok, floor} = create_floor(scope, %{"name" => "Mine"})
      {:ok, other} = create_floor(scope, %{"name" => "Theirs"})

      assert {:error, %Ecto.Changeset{errors: errors}} =
               rename_floor(scope, floor.id, %{"default_revision_id" => other.default_revision_id})

      assert Keyword.has_key?(errors, :default_revision_id)
      assert %{default_revision_id: default} = Floors.get_floor!(scope, floor.id)
      assert default == floor.default_revision_id
    end
  end

  defp repositories_tree(%{tmp_dir: dir}) do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Repositories"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    [_, packer] =
      for name <- ["lead", "packer"] do
        {:ok, station} =
          ByID.create_station(owner, floor.default_revision_id, %{
            "group_id" => group.id,
            "name" => name
          })

        station
      end

    {:ok, work_order, _version} =
      submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Prepare the delivery",
        "budget_nano" => 100
      })

    root = work_order.root_work_item_id

    %{
      dir: dir,
      member: member,
      floor: floor,
      packer: packer,
      work_order: work_order,
      root: root,
      supplier: worker_scope(root)
    }
  end

  defp create(ctx, attrs), do: CrossContext.create_repository(ctx.supplier, ctx.root, attrs)

  defp work_parts(ctx) do
    {:ok, root} = Work.fetch_work_item(ctx.root)

    parts = [
      %{"key" => "core", "title" => "Core"},
      %{"key" => "build", "title" => "Build"}
    ]

    {:ok, work_plan} = Planning.upsert_work_plan(ctx.supplier, root, %{"parts" => parts})
    %{parts: work_plan.parts}
  end

  defp create_child(ctx, attrs) do
    attrs =
      Map.merge(
        %{
          "supplier" => "packer",
          "title" => "Pack",
          "request" => "Pack it.",
          "acceptance" => "It is packed.",
          "budget_nano" => 10
        },
        attrs
      )

    CrossContext.create_child_work_item(ctx.supplier, to_string(ctx.root), attrs)
  end

  defp child_work_part(ctx) do
    {:ok, child} = create_child(ctx, %{})
    worker = worker_scope(child.id)
    {:ok, assigned} = Work.fetch_work_item(child.id)
    parts = [%{"key" => "pack", "title" => "Pack", "state" => "started"}]
    {:ok, _} = Planning.upsert_work_plan(worker, assigned, %{"parts" => parts})

    %{child: child.id}
  end

  defp cancel(scope, work_item_id) do
    assert {:ok, %{state: "cancelled"}} =
             CrossContext.act_on_item(scope, to_string(work_item_id), "cancel", %{})
  end

  defp part_states(ctx, work_item_id) do
    {:ok, work_item} = Work.fetch_work_item(work_item_id)

    for part <- Planning.get_work_plan!(ctx.member, work_item).parts,
        do: {part.key, part.state}
  end

  defp commit(ctx, repository_id, name) do
    local = Path.join(ctx.dir, name)
    remote = Path.join([Environment.data_dir(), "git", repository_id <> ".git"])
    git(ctx.dir, ["clone", remote, local])
    File.write!(Path.join(local, "payload"), name)
    git(local, ["add", "payload"])
    git(local, ~w(-c user.name=Test -c user.email=test@example.test commit -m Change))
    git(local, ["push", "origin", "HEAD:main"])
  end

  defp git(dir, args) do
    {output, 0} = System.cmd("git", args, cd: dir, stderr_to_stdout: true)
    output
  end

  describe "create_repository/3" do
    @describetag :tmp_dir
    setup :repositories_tree

    test "the supplier creates a Repository and its History entry", ctx do
      assert {:ok, repository} = create(ctx, %{"name" => "app", "deliverable" => true})
      assert %{name: "app", deliverable: true} = repository
      assert repository.work_order_id == to_string(ctx.work_order.id)

      assert [entry] =
               Repo.all(
                 from entry in WorkOrderHistoryEntry,
                   where: entry.kind == "repository_created"
               )

      assert entry.work_item_id == ctx.root

      assert entry.detail == %{
               "repository_id" => repository.id,
               "name" => "app",
               "deliverable" => true
             }
    end

    test "only the supplier of an open Work Item creates one", ctx do
      assert {:error, {:forbidden, _}} =
               CrossContext.create_repository(ctx.member, ctx.root, %{"name" => "app"})

      assert {:error, {:forbidden, _}} =
               CrossContext.create_repository(
                 stranger_scope(ctx.root),
                 ctx.root,
                 %{"name" => "app"}
               )

      assert_raise Ecto.Query.CastError, fn ->
        CrossContext.create_repository(ctx.supplier, "nope", %{"name" => "app"})
      end

      {:ok, _, _version} = cancel_work_item(ctx.member, ctx.root, %{"reason" => "Stop"})

      assert {:error, {:rule, "Work Item " <> _}} = create(ctx, %{"name" => "app"})
    end

    test "refuses an invalid name or deliverable", ctx do
      assert {:error, changeset} = create(ctx, %{"name" => "../app"})
      assert %{name: ["has invalid format"]} = errors_on(changeset)
      assert {:error, changeset} = create(ctx, %{"name" => "app", "deliverable" => "yes"})
      assert %{deliverable: ["must be a boolean"]} = errors_on(changeset)
    end
  end

  describe "list_repositories/3 and access_repository/4" do
    @describetag :tmp_dir
    setup :repositories_tree

    setup ctx do
      {:ok, _} = create(ctx, %{"name" => "app", "deliverable" => true})
      {:ok, _} = create(ctx, %{"name" => "notes"})
      :ok
    end

    test "a caller who sees the Work Order lists its Repositories", ctx do
      id = to_string(ctx.work_order.id)

      assert {:ok, %{data: [%{name: "app"}, %{name: "notes"}]}} =
               CrossContext.list_repositories(ctx.member, id, %{})

      assert {:ok, %{data: [%{name: "app"}]}} =
               CrossContext.list_repositories(ctx.supplier, id, %{"deliverable" => "true"})

      stranger = stranger_scope(Ids.new_work_item_id())
      assert {:error, :not_found} = CrossContext.list_repositories(stranger, id, %{})

      assert {:error, :not_found} =
               CrossContext.list_repositories(stranger, missing_work_order_id(), %{})
    end

    test "users and workers fetch, and only workers push", ctx do
      id = to_string(ctx.work_order.id)

      assert {:ok, %{name: "app"}} =
               CrossContext.access_repository(ctx.member, id, "app", "upload-pack")

      assert {:ok, %{name: "app"}} =
               CrossContext.access_repository(ctx.supplier, id, "app", "upload-pack")

      assert {:ok, %{name: "app"}} =
               CrossContext.access_repository(ctx.supplier, id, "app", "receive-pack")

      assert {:error, {:forbidden, _}} =
               CrossContext.access_repository(ctx.member, id, "app", "receive-pack")

      assert {:error, {:unknown_repository, _, "absent"}} =
               CrossContext.access_repository(ctx.member, id, "absent", "upload-pack")
    end

    test "refuses a worker of another Work Order, and is not found for a missing one", ctx do
      id = to_string(ctx.work_order.id)
      stranger = stranger_scope(Ids.new_work_item_id())

      assert {:error, :not_found} =
               CrossContext.access_repository(stranger, id, "app", "receive-pack")

      assert {:error, :not_found} =
               CrossContext.access_repository(stranger, id, "app", "upload-pack")

      assert {:error, :not_found} =
               CrossContext.access_repository(
                 ctx.supplier,
                 missing_work_order_id(),
                 "app",
                 "receive-pack"
               )
    end
  end

  describe "create_child_work_item/3" do
    @describetag :tmp_dir
    setup [:repositories_tree, :work_parts]

    test "gives the Work Item its Work Plan, with the caller's Work Part it contributes to",
         ctx do
      core = Enum.find(ctx.parts, &(&1.key == "core"))
      {:ok, with_part} = create_child(ctx, %{"work_part" => "core"})
      {:ok, without_part} = create_child(ctx, %{})
      root = ctx.root

      assert %{
               parent_work_item_id: ^root,
               parts: [],
               contributes_to_work_part_id: contributes_to_id
             } =
               Planning.get_work_plan(ctx.supplier, with_part)

      assert contributes_to_id == core.id

      assert %{parent_work_item_id: ^root, parts: [], contributes_to_work_part_id: nil} =
               Planning.get_work_plan(ctx.supplier, without_part)
    end

    test "creates no Work Item for a key that is not one of the caller's Work Parts", ctx do
      assert {:error, {:rule, "Your Work Plan has no Work Part with key cor. " <> _}} =
               create_child(ctx, %{"work_part" => "cor"})

      assert {:ok, %{data: []}} = Work.list_children(ctx.supplier, ctx.root, %{})
    end

    test "lets a user, the parent's Worker and its own Worker read the Work Plan", ctx do
      {:ok, child} = create_child(ctx, %{})
      {:ok, sibling} = create_child(ctx, %{})
      {:ok, root} = Work.fetch_work_item(ctx.root)
      own = worker_scope(child.id)
      other = worker_scope(sibling.id)

      for scope <- [ctx.member, ctx.supplier, own] do
        assert %{parts: []} = Planning.get_work_plan(scope, child)
      end

      assert Planning.get_work_plan(other, child) == nil
      assert Planning.get_work_plan(stranger_scope(child.id), child) == nil
      assert Planning.get_work_plan(own, root) == nil
    end

    test "keeps the parent and the Work Part it contributes to when the new Worker plans", ctx do
      {:ok, child} = create_child(ctx, %{"work_part" => "core"})
      own = worker_scope(child.id)
      {:ok, assigned} = Work.fetch_work_item(child.id)
      parts = [%{"key" => "assemble", "title" => "Assemble it"}]
      {:ok, _} = Planning.upsert_work_plan(own, assigned, %{"parts" => parts})
      [core | _] = ctx.parts
      {root, core_id} = {ctx.root, core.id}

      assert %{
               parent_work_item_id: ^root,
               contributes_to_work_part_id: ^core_id,
               parts: [%{key: "assemble"}]
             } = Planning.get_work_plan(ctx.supplier, child)
    end
  end

  describe "cancelled Work Items" do
    @describetag :tmp_dir
    setup [:repositories_tree, :work_parts, :child_work_part]

    test "cancelling a Work Item cancels the open Work Parts of it and of those below it", ctx do
      cancel(ctx.member, ctx.root)

      assert part_states(ctx, ctx.root) == [{"core", :cancelled}, {"build", :cancelled}]
      assert part_states(ctx, ctx.child) == [{"pack", :cancelled}]
    end

    test "cancelling a child leaves the Work Parts of its parent", ctx do
      cancel(ctx.supplier, ctx.child)

      assert part_states(ctx, ctx.root) == [{"core", :planned}, {"build", :planned}]
      assert part_states(ctx, ctx.child) == [{"pack", :cancelled}]
    end

    test "accepting a Work Item cancels the Work Parts of the open ones it cancels", ctx do
      {:ok, root} = Work.fetch_work_item(ctx.root)
      parts = [%{"key" => "core", "state" => "done"}, %{"key" => "build", "state" => "done"}]
      {:ok, _} = Planning.upsert_work_plan(ctx.supplier, root, %{"parts" => parts})

      {:ok, _, _version} =
        commit_work_item(ctx.supplier, ctx.root, %{"understanding" => "I will"})

      {:ok, _} =
        CrossContext.act_on_item(ctx.supplier, ctx.root, "return", %{"result" => "Done"})

      {:ok, _} = CrossContext.act_on_item(ctx.member, ctx.root, "accept", %{})

      assert part_states(ctx, ctx.root) == [{"core", :done}, {"build", :done}]
      assert part_states(ctx, ctx.child) == [{"pack", :cancelled}]
    end
  end

  describe "returning the root Work Item" do
    @describetag :tmp_dir
    setup :repositories_tree

    test "tells only its Worker which Work Parts have not ended", ctx do
      {:ok, work_item} = Work.fetch_work_item(ctx.root)
      parts = [%{"key" => "core", "title" => "Core"}]
      {:ok, _} = Planning.upsert_work_plan(ctx.supplier, work_item, %{"parts" => parts})
      return = &CrossContext.act_on_item(&1, ctx.root, "return", %{"result" => "Ready"})

      assert {:error, {:rule, "These Work Parts are not done or cancelled: core." <> _}} =
               return.(ctx.supplier)

      assert {:error, {:forbidden, _}} = return.(stranger_scope(ctx.root))
    end

    test "attaches a bundle of each deliverable Repository with commits", ctx do
      {:ok, app} = create(ctx, %{"name" => "app", "deliverable" => true})
      {:ok, _} = create(ctx, %{"name" => "empty", "deliverable" => true})
      {:ok, notes} = create(ctx, %{"name" => "notes"})
      commit(ctx, app.id, "app")
      commit(ctx, notes.id, "notes")

      {:ok, _, _version} =
        commit_work_item(ctx.supplier, ctx.root, %{"understanding" => "I will"})

      assert {:ok, _, _version} =
               return_work_item(ctx.supplier, ctx.root, %{
                 "result" => "Done",
                 "attachments" => [%{"label" => "Photo", "url" => "https://example.com/photo"}]
               })

      assert %WorkItemReturned{
               attachments: [%Attachment{label: "Photo"}],
               bundles: [%Attachment{label: "app.bundle", file_sha256: sha256}]
             } = List.last(stored_events(ctx.work_order))

      WorkSubscribers.run([Projections.Attachments.projection()])

      assert {:ok, %{sha256: ^sha256}} =
               Floors.fetch_file(
                 ctx.member,
                 ctx.floor.id,
                 sha256,
                 Work.attached_files(ctx.member)
               )

      assert ["Photo", "app.bundle"] =
               Repo.all(
                 from a in Views.WorkItemAttachment,
                   where: a.work_item_id == ^ctx.root and a.kind == "returned",
                   order_by: a.position,
                   select: a.label
               )
    end

    test "a child Work Item returns no bundles", ctx do
      {:ok, app} = create(ctx, %{"name" => "app", "deliverable" => true})
      commit(ctx, app.id, "app")

      {:ok, work_order, _version} =
        create_child_work_item(ctx.supplier, ctx.root, %{
          "title" => "Packing",
          "request" => "Pack it",
          "budget_nano" => 40,
          "supplier" => "packer"
        })

      [child] = work_order.work_items[ctx.root].child_ids
      child_supplier = worker_scope(child)

      {:ok, _, _version} =
        commit_work_item(child_supplier, child, %{"understanding" => "I will"})

      {:ok, _, _version} = return_work_item(child_supplier, child, %{"result" => "Packed"})

      assert %WorkItemReturned{bundles: []} = List.last(stored_events(ctx.work_order))
    end
  end

  defp history_tree(_ctx) do
    owner_user = AcceptanceFixtures.user(:owner)
    member_user = AcceptanceFixtures.user(:member)
    owner = Accounts.scope_for_user(owner_user)
    member = Accounts.scope_for_user(member_user)
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "History"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    station = fn name ->
      {:ok, station} =
        ByID.create_station(owner, floor.default_revision_id, %{
          "group_id" => group.id,
          "name" => name
        })

      station
    end

    Enum.each(["lead", "packer"], station)

    {:ok, submitted, _version} =
      submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Prepare the delivery",
        "budget_nano" => 100
      })

    root = to_string(submitted.root_work_item_id)
    supplier = history_worker(root)

    {:ok, work_order, _version} =
      create_child_work_item(supplier, root, %{
        "title" => "Packing",
        "request" => "Pack it",
        "budget_nano" => 40,
        "supplier" => "packer"
      })

    child = to_string(hd(work_order.work_items[submitted.root_work_item_id].child_ids))

    projection = %{
      Projections.History.projection()
      | name: "work_order_history_#{System.unique_integer([:positive])}"
    }

    start_supervised!(EventStore.subscriber_spec(projection, callers: [self()]))

    %{
      owner: owner,
      member: member,
      member_email: member_user.email,
      projection: projection,
      work_order_id: to_string(submitted.id),
      root: root,
      child: child,
      supplier: supplier,
      packer: history_worker(child)
    }
  end

  defp history_worker(work_item_id), do: worker_scope(work_item_id)

  defp settle(ctx) do
    for stream <- [ctx.work_order_id, ctx.root, ctx.child],
        {:ok, [_ | _] = events} <- [EventStore.read(stream)],
        do:
          true =
            EventStore.await_subscriber(ctx.projection, stream, length(events)) in [
              :ok,
              {:error, :event_not_found}
            ]

    :ok
  end

  defp history(scope, ctx, page \\ %{}) do
    settle(ctx)
    {:ok, page} = Work.list_history(scope, ctx.work_order_id, page)
    page
  end

  defp named_history(ctx, kind) do
    settle(ctx)

    ctx.member
    |> CrossContext.get_work_order_history!(ctx.work_order_id)
    |> Enum.filter(&(&1.kind == kind))
  end

  defp kinds(page), do: Enum.map(page.data, &{to_string(&1.work_item_id), &1.kind})

  describe "the History of a Work Order" do
    setup :history_tree

    test "gives the whole History of a Work Order as a list, oldest first", ctx do
      {:ok, _, _version} =
        commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})

      {:ok, _, _version} = report_spend(ctx.packer, ctx.child, %{"amount_nano" => 5})

      %{data: entries} = history(ctx.member, ctx)
      whole = CrossContext.get_work_order_history!(ctx.member, ctx.work_order_id)

      assert Enum.map(entries, & &1.seq) == Enum.map(whole, & &1.seq)
    end

    test "writes an entry for each event a user should see, oldest first", ctx do
      {:ok, _, _version} =
        commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})

      {:ok, _, _version} = report_spend(ctx.packer, ctx.child, %{"amount_nano" => 5})
      {:ok, _, _version} = return_work_item(ctx.packer, ctx.child, %{"result" => "Packed"})

      {:ok, _, _version} =
        reject_work_item(ctx.supplier, ctx.child, %{"reason" => "Wrong box"})

      %{data: [submitted, created, committed, returned, rejected], next_after: nil} =
        history(ctx.member, ctx, %{"kind" => "submitted,created,committed,returned,rejected"})

      assert %{
               kind: "submitted",
               actor: %{"kind" => "user"},
               from_state: nil,
               to_state: "in_handoff",
               detail: %{"title" => "Delivery"},
               request_text: %{body: "Prepare the delivery"}
             } = submitted

      assert %{
               kind: "created",
               actor: %{"kind" => "station"},
               to_state: "in_handoff",
               detail: %{"title" => "Packing", "budget_nano" => 40},
               request_text: %{body: "Pack it"}
             } = created

      assert to_string(created.work_item_id) == ctx.child

      assert %{
               kind: "committed",
               actor: %{"kind" => "station"},
               from_state: "in_handoff",
               to_state: "in_work",
               understanding_text_id: understanding_id,
               understanding_text: %{body: "OK"}
             } = committed

      assert %{from_state: "in_work", to_state: "in_review", result_text: %{body: "Packed"}} =
               returned

      assert %{
               kind: "rejected",
               from_state: "in_review",
               to_state: "in_work",
               detail: %{"attempt" => 1},
               reason_text: %{body: "Wrong box"}
             } = rejected

      assert submitted.seq < created.seq and created.seq < committed.seq
      assert understanding_id == Text.id(committed.work_order_id, "OK")
      refute Map.has_key?(committed.detail, "understanding_text_id")
    end

    test "tells the life of the Workers of a Work Item in the words of Work", ctx do
      {:ok, _, _version} = Work.report_worker_started(Scope.system(), ctx.child, ctx.child)

      {:ok, _, _version} =
        Work.report_worker_gone(Scope.system(), ctx.child, ctx.child, "It stopped.")

      entries =
        history(ctx.member, ctx, %{"kind" => "worker_assigned,worker_started,worker_gone"}).data

      assert [assigned, started, gone] =
               Enum.filter(entries, &(to_string(&1.work_item_id) == ctx.child))

      assert {"worker_assigned", "worker_started", "worker_gone"} =
               {assigned.kind, started.kind, gone.kind}

      assert %{"reason" => "It stopped."} = gone.detail

      for entry <- [assigned, started, gone],
          do: refute(Map.has_key?(entry.detail, "worker_reference"))
    end

    test "names each actor as it is when the History is read", ctx do
      {:ok, _, _version} =
        commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})

      settle(ctx)
      {:ok, work_item_id} = Ids.parse_work_item_id(ctx.child)
      work_item = Repo.get!(Work.Views.WorkItem, work_item_id)
      station = Repo.get!(Matara.Revisions.Station, work_item.station_id)
      station |> Ecto.Changeset.change(name: "shipper") |> Repo.update!()

      assert [%{actor: %{"name" => "shipper"}}] = named_history(ctx, "committed")

      for {kind, name} <- [{"station", "station"}, {"user", "user"}] do
        entry =
          Repo.get_by!(WorkOrderHistoryEntry,
            kind: "committed",
            work_order_id: work_item.work_order_id
          )

        actor = %{"kind" => kind, "id" => Ecto.UUID.generate()}
        entry |> Ecto.Changeset.change(actor: actor) |> Repo.update!()

        expected = "[a deleted #{name}]"

        assert [%{actor: %{"name" => ^expected}}] = named_history(ctx, "committed")
      end
    end

    test "lists newest first, in pages, and only the kinds asked for", ctx do
      {:ok, _, _version} =
        commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})

      {:ok, _, _version} = return_work_item(ctx.packer, ctx.child, %{"result" => "Packed"})

      kinds = "submitted,created,committed,returned"
      page = history(ctx.member, ctx, %{"order" => "desc", "limit" => "2", "kind" => kinds})
      assert [{_, "returned"}, {_, "committed"}] = kinds(page)

      {:ok, rest} =
        Work.list_history(ctx.member, ctx.work_order_id, %{
          "order" => "desc",
          "kind" => kinds,
          "before" => to_string(page.next_before)
        })

      assert [{_, "created"}, {_, "submitted"}] = kinds(rest)

      assert [{_, "submitted"}, {_, "returned"}] =
               kinds(history(ctx.member, ctx, %{"kind" => "submitted,returned"}))

      assert {:error, %Ecto.Changeset{errors: [kind: _]}} =
               Work.list_history(ctx.member, ctx.work_order_id, %{"kind" => "nope"})
    end

    test "refuses a worker, and is not found for a missing one", ctx do
      stranger = stranger_scope(missing_work_item_id())

      assert {:error, :not_found} = Work.list_history(stranger, ctx.work_order_id, %{})
      assert {:error, :not_found} = Work.subscribe_history(stranger, ctx.work_order_id)
      assert :ok = Work.subscribe_history(ctx.packer, ctx.work_order_id)

      assert {:error, :not_found} =
               Work.list_history(ctx.member, missing_work_order_id(), %{})

      assert {:error, :not_found} =
               Work.subscribe_history(ctx.member, missing_work_order_id())
    end

    test "writes the Blockers raised and cleared on a Work Item", ctx do
      {:ok, _, _version} =
        commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})

      blocker_fixture(ctx.child, %{"reason" => "image_incompatible", "detail" => "no arm64"})

      {:ok, _, _version} =
        Work.retry_work_item(ctx.owner, ctx.child, %{"reason" => "Rebuilt the image"})

      assert [raised, cleared] =
               history(ctx.member, ctx, %{"kind" => "blocker_raised,blocker_cleared"}).data

      assert %{
               actor: %{"kind" => "station"},
               to_state: nil,
               detail: %{"reason" => "image_incompatible", "detail" => "no arm64"}
             } = raised

      assert %{
               actor: %{"kind" => "user"},
               detail: %{"blocker_id" => blocker_id},
               reason_text: %{body: "Rebuilt the image"}
             } = cleared

      assert blocker_id == raised.detail["blocker_id"]
    end

    test "tells subscribers when the History changes", ctx do
      :ok = Work.subscribe_history(ctx.member, ctx.work_order_id)

      {:ok, _, _version} =
        commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})

      settle(ctx)

      work_order_id = ctx.work_order_id
      assert_receive {:work_order_history, ^work_order_id}
    end

    test "tells subscribers of the Work Orders when one changes", ctx do
      :ok = Work.subscribe_work_orders()

      {:ok, _, _version} =
        commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})

      settle(ctx)

      assert_receive :work_orders_changed
    end

    test "gives the last push back of the root Work Item with its reasons and round", ctx do
      assert Work.root_push_back(ctx.work_order_id) == nil

      {:ok, _, _version} =
        push_back_work_item(ctx.packer, ctx.child, %{"reasons" => "Which box?"})

      {:ok, _, _version} =
        push_back_work_item(ctx.supplier, ctx.root, %{"reasons" => "Which door?"})

      {:ok, _, _version} = amend_work_item(ctx.member, ctx.root, %{"reply" => "Front"})

      {:ok, _, _version} =
        push_back_work_item(ctx.supplier, ctx.root, %{"reasons" => "Which floor?"})

      settle(ctx)

      assert %{reasons: "Which floor?", round: 2} = Work.root_push_back(ctx.work_order_id)
    end

    test "another writer writes an entry in its own transaction", ctx do
      settle(ctx)
      {:ok, work_item_id} = Ids.parse_work_item_id(ctx.child)
      {:ok, work_order_id} = Ids.parse_work_order_id(ctx.work_order_id)

      attrs = %{
        work_order_id: work_order_id,
        work_item_id: work_item_id,
        kind: "paused",
        actor: :system,
        to_state: :paused,
        detail: %{note: "by hand"}
      }

      assert {:error, :rolled_back} =
               Repo.transact(fn ->
                 History.write(attrs)
                 {:error, :rolled_back}
               end)

      {:ok, entry} = Repo.transact(fn -> {:ok, History.write(attrs)} end)

      assert %WorkOrderHistoryEntry{from_state: "in_handoff", to_state: "paused"} = entry

      assert [{_, "submitted"}, {_, "created"}, {_, "paused"}] =
               kinds(history(ctx.member, ctx, %{"kind" => "submitted,created,paused"}))
    end
  end

  defp screen_tree(_ctx) do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    stranger = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Screen"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    {:ok, _} =
      ByID.create_station(owner, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "lead"
      })

    submit = fn title ->
      {:ok, submitted, _version} =
        submit_work_order(member, %{
          "floor_id" => floor.id,
          "title" => title,
          "request" => "Do it",
          "budget_nano" => 100
        })

      root = to_string(submitted.root_work_item_id)

      %{
        id: submitted.id,
        root: root,
        supplier: worker_scope(root)
      }
    end

    orders =
      Map.new(
        ~w(a b asked reviewed pushed accepted cancelled)a,
        &{&1, submit.(to_string(&1))}
      )

    {:ok, _, _version} =
      report_spend(orders.b.supplier, orders.b.root, %{"amount_nano" => 30})

    {:ok, _, _version} =
      Work.raise_blocker(orders.b.supplier, orders.b.root, %{"reason" => "crashes"})

    WorkSubscribers.run([Projections.Blockers.projection()])

    {:ok, _} = post_ask(orders.asked.supplier, orders.asked.root, %{"text" => "Which door?"})
    return(orders.reviewed)

    {:ok, _, _version} =
      push_back_work_item(orders.pushed.supplier, orders.pushed.root, %{
        "reasons" => "Which address?"
      })

    return(orders.accepted)
    {:ok, _, _version} = accept_work_item(member, orders.accepted.root, %{})

    {:ok, _, _version} =
      cancel_work_item(member, orders.cancelled.root, %{"reason" => "Late"})

    %{owner: owner, member: member, stranger: stranger, floor: floor, orders: orders}
  end

  defp return(order) do
    {:ok, _, _version} =
      commit_work_item(order.supplier, order.root, %{"understanding" => "OK"})

    {:ok, _, _version} = return_work_item(order.supplier, order.root, %{"result" => "Done"})
  end

  defp titles(scope, limit) do
    {:ok, %{data: data, more?: more?}} = Work.list_screen_work_orders(scope, limit)
    {Enum.map(data, & &1.title), more?}
  end

  describe "list_screen_work_orders/2" do
    setup :screen_tree

    test "lists the open ones before the ended, the newest first", ctx do
      for scope <- [ctx.member, ctx.owner, ctx.stranger] do
        assert titles(scope, 10) ==
                 {~w(pushed reviewed asked b a cancelled accepted), false}
      end
    end

    test "takes a limit and tells whether there are more", ctx do
      assert titles(ctx.member, 2) == {~w(pushed reviewed), true}
      assert titles(ctx.member, 6) == {~w(pushed reviewed asked b a cancelled), true}

      assert titles(ctx.member, 7) ==
               {~w(pushed reviewed asked b a cancelled accepted), false}
    end

    test "gives each Work Order what the screen shows", ctx do
      {:ok, %{data: rows}} = Work.list_screen_work_orders(ctx.member, 10)
      rows = Map.new(rows, &{&1.title, &1})
      floor_id = ctx.floor.id

      assert %{
               floor_id: ^floor_id,
               state: "in_handoff",
               budget_nano: 100,
               spent_nano: 30,
               blocked: true,
               created_at: %DateTime{},
               ended_at: nil,
               ask_count: 0
             } = rows["b"]

      assert %{blocked: false, ask_count: 1} = rows["asked"]
      assert %{state: "in_review", ask_count: 0} = rows["reviewed"]
      assert %{state: "accepted", ended_at: %DateTime{}} = rows["accepted"]
      assert %{state: "cancelled", ended_at: %DateTime{}} = rows["cancelled"]
      assert rows["b"].id == ctx.orders.b.id

      {:ok, %{data: rows}} = Work.list_screen_work_orders(ctx.stranger, 10)
      assert Enum.all?(rows, &(&1.ask_count == 0))
    end

    test "refuses everyone but a user", ctx do
      worker = worker_scope(to_string(ctx.orders.b.root))

      assert {:error, :forbidden} = Work.list_screen_work_orders(worker, 10)
    end
  end

  defp item(scope, id), do: Work.get_work_item!(scope, id)

  defp station(owner, revision_id, group_id, name) do
    assert {:ok, station} =
             ByID.create_station(owner, revision_id, %{
               "group_id" => group_id,
               "name" => name
             })

    station
  end

  describe "act_on_item/4" do
    test "an Owner can retry a blocked child" do
      subscribers = WorkSubscribers.all()
      owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
      {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Retry blocked child"})
      revision = floor.default_revision_id
      {:ok, %{data: [group]}} = Revisions.list_groups(owner, revision, %{})
      station(owner, revision, group.id, "lead")
      build = station(owner, revision, group.id, "build")

      attrs = %{"title" => "Build", "request" => "Build", "budget_nano" => 100}

      {:ok, %{root_work_item_id: root}, _version} =
        submit_work_order(owner, Map.put(attrs, "floor_id", floor.id))

      root = to_string(root)

      {:ok, child} =
        create_child(worker_scope(root), root, Map.put(attrs, "supplying_station_id", build.id))

      blocker_fixture(to_string(child.id))
      blocker_fixture(to_string(child.id), %{"reason" => "needs_access"})
      WorkSubscribers.run(subscribers)
      assert %{blockers: [_, _]} = item(owner, child.id)
      assert {:ok, _} = CrossContext.act_on_item(owner, to_string(child.id), "retry", %{})
      WorkSubscribers.run(subscribers)
      assert %{blockers: []} = item(owner, child.id)

      assert {:error, {:rule, message}} =
               CrossContext.act_on_item(owner, to_string(child.id), "retry", %{})

      assert message == "Work Item #{child.id} has no open Blocker to clear."
    end
  end

  defp floor_rows_tree(_ctx) do
    owner = AcceptanceFixtures.user(:owner)
    scope = Accounts.scope_for_user(owner)
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))

    %{subscribers: WorkSubscribers.all(), scope: scope, member: member}
  end

  defp floor(scope, name) do
    assert {:ok, floor} = CrossContext.create_floor(scope, %{"name" => name})
    floor
  end

  defp add_station(scope, revision_id, name) do
    assert {:ok, %{data: [group | _]}} = Revisions.list_groups(scope, revision_id, %{})

    assert {:ok, _station} =
             ByID.create_station(scope, revision_id, %{
               "group_id" => group.id,
               "name" => name
             })
  end

  defp submit(_ctx, scope, floor, title) do
    assert {:ok, work_order, _version} =
             submit_work_order(scope, %{
               "floor_id" => floor.id,
               "title" => title,
               "request" => "Deliver it",
               "budget_nano" => 40_000_000_000
             })

    root = Repo.get!(Views.WorkItem, work_order.root_work_item_id)
    %{root_item_id: to_string(root.id), created_at: root.created_at}
  end

  describe "list_floor_rows/2" do
    setup :floor_rows_tree

    test "lists Floors by name with the counts of the default Revision", ctx do
      beta = floor(ctx.scope, "Beta")
      alpha = floor(ctx.scope, "Alpha")
      add_station(ctx.scope, alpha.default_revision_id, "build")
      add_station(ctx.scope, alpha.default_revision_id, "review")
      submit(ctx, ctx.scope, alpha, "Freeze the first Revision")

      assert {:ok, fork} = Revisions.fork_revision(ctx.scope, alpha.default_revision_id)
      add_station(ctx.scope, fork.id, "extra")

      assert {:ok, %{data: [first, second], more?: false}} =
               CrossContext.list_floor_rows(ctx.scope, 10)

      assert [first.id, second.id] == [alpha.id, beta.id]
      assert first.name == "Alpha"
      assert first.default_revision_number == 1
      assert first.revision_count == 2
      assert first.station_count == 2
      assert second.default_revision_number == 1
      assert second.revision_count == 1
      assert second.station_count == 0
    end

    test "counts the open Work Orders, and the last submission", ctx do
      alpha = floor(ctx.scope, "Alpha")
      beta = floor(ctx.scope, "Beta")
      add_station(ctx.scope, alpha.default_revision_id, "build")
      cancelled = submit(ctx, ctx.scope, alpha, "Cancelled delivery")
      asked = submit(ctx, ctx.member, alpha, "Delivery with an Ask")
      last = submit(ctx, ctx.scope, alpha, "Plain delivery")

      assert {:ok, _} = act(ctx.scope, cancelled.root_item_id, "cancel", %{})

      assert {:ok, _} =
               post_ask(worker_scope(asked.root_item_id), asked.root_item_id, %{
                 "text" => "Which release?"
               })

      WorkSubscribers.run(ctx.subscribers)

      assert {:ok, %{data: [first, second]}} = CrossContext.list_floor_rows(ctx.scope, 10)
      assert first.id == alpha.id
      assert first.open == 2
      assert first.last_submitted_at == last.created_at
      assert second.id == beta.id
      assert {second.open, second.last_submitted_at} == {0, nil}
    end

    test "reads one more Floor than the limit to tell whether there are more", ctx do
      for name <- ["A", "B", "C"], do: floor(ctx.scope, name)

      assert {:ok, %{data: rows, more?: true}} = CrossContext.list_floor_rows(ctx.scope, 2)
      assert Enum.map(rows, & &1.name) == ["A", "B"]
      assert {:ok, %{data: rows, more?: false}} = CrossContext.list_floor_rows(ctx.scope, 3)
      assert Enum.map(rows, & &1.name) == ["A", "B", "C"]
    end
  end

  describe "delete_floor/2" do
    setup :floor_rows_tree

    test "a deleted Floor is gone for callers but its row stays", %{scope: scope} do
      %{id: floor} = floor(scope, "Gone")

      assert {:ok, %{id: ^floor}} = ByID.delete_floor(scope, floor)

      assert {:ok, %{data: []}} = Floors.list_floors(scope, %{})
      assert {:error, :not_found} = Revisions.list_revisions(scope, floor, %{})

      assert {:error, :not_found} =
               Floors.list_files(scope, floor, %{}, Work.attached_files(scope))

      assert_raise Ecto.NoResultsError, fn -> rename_floor(scope, floor, %{"name" => "Back"}) end
      assert_raise Ecto.NoResultsError, fn -> ByID.delete_floor(scope, floor) end

      assert %DateTime{} = Repo.one!(from f in Floor, where: f.id == ^floor, select: f.deleted_at)
    end

    test "a Floor with a Work Order is not deleted", %{scope: scope} = ctx do
      %{id: floor} = busy = floor(scope, "Busy")
      add_station(scope, busy.default_revision_id, "lead")
      submit(ctx, scope, busy, "Keep the Floor")

      assert {:error, changeset} = ByID.delete_floor(scope, floor)
      assert %{work_orders: ["are still associated with this entry"]} = errors_on(changeset)

      assert nil == Repo.one!(from f in Floor, where: f.id == ^floor, select: f.deleted_at)
      assert {:ok, %{data: [%{id: ^floor}]}} = Floors.list_floors(scope, %{})
    end
  end

  describe "hard_delete_floor/2" do
    setup :floor_rows_tree

    test "a deleted Floor's name stays taken until the hard delete", %{scope: scope} do
      %{id: floor} = floor(scope, "Reserved")
      %{id: other} = floor(scope, "Other")
      {:ok, _} = ByID.delete_floor(scope, floor)

      assert {:error, %Ecto.Changeset{}} = create_floor(scope, %{"name" => "Reserved"})
      assert {:error, %Ecto.Changeset{}} = rename_floor(scope, other, %{"name" => "Reserved"})

      backdate(floor, 12 * 60)
      assert {:ok, ^floor} = CrossContext.hard_delete_floor(Scope.system(), floor)

      assert {:ok, %{name: "Reserved"}} = create_floor(scope, %{"name" => "Reserved"})
    end

    test "the hard delete removes a deleted Floor", %{scope: scope} do
      %{id: floor} = floor(scope, "Removed")
      {:ok, _} = ByID.delete_floor(scope, floor)

      assert {:ok, ^floor} = CrossContext.hard_delete_floor(Scope.system(), floor)
      refute Repo.exists?(from f in Floor, where: f.id == ^floor)
    end

    test "the hard delete leaves Floors that are not deleted", %{scope: scope} do
      %{id: floor} = floor(scope, "Kept")
      assert {:ok, []} = Floors.floors_due_for_hard_delete(Scope.system())
      assert {:error, :not_found} = CrossContext.hard_delete_floor(Scope.system(), floor)
      assert {:ok, %{data: [%{id: ^floor}]}} = Floors.list_floors(scope, %{})
    end

    test "only the system scope runs the hard delete", %{scope: scope} do
      %{id: floor} = floor(scope, "Scoped")
      {:ok, _} = ByID.delete_floor(scope, floor)
      backdate(floor, 12 * 60)

      assert {:error, :forbidden} = Floors.floors_due_for_hard_delete(scope)
      assert {:error, :forbidden} = CrossContext.hard_delete_floor(scope, floor)
    end
  end

  defp worker_floors_tree(_ctx) do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    own = worker_floor(owner, "Own")
    other = worker_floor(owner, "Other")
    %{worker: worker_scope(own.item), own: own, other: other}
  end

  defp worker_floor(owner, name) do
    floor = floor(owner, name)
    add_station(owner, floor.default_revision_id, "lead")

    {:ok, %{root_work_item_id: item}, _version} =
      submit_work_order(owner, %{
        "floor_id" => floor.id,
        "title" => name,
        "request" => "Work on #{name}",
        "budget_nano" => 100
      })

    %{floor: floor.id, item: to_string(item)}
  end

  describe "update_floor/3 and delete_floor/2 by a worker" do
    @describetag :tmp_dir
    setup :worker_floors_tree

    test "a worker may not change another Floor", %{worker: worker, other: other} = ctx do
      assert_raise Ecto.NoResultsError, fn -> Floors.get_floor!(worker, other.floor) end
      floor = Floors.get_floor!(Scope.system(), other.floor)
      assert {:error, :forbidden} = CrossContext.update_floor(worker, floor, %{"name" => "Taken"})
      assert {:error, :forbidden} = CrossContext.delete_floor(worker, floor)

      path = Path.join(ctx.tmp_dir, "upload.txt")
      File.write!(path, "upload")
      upload = %Plug.Upload{path: path, content_type: "text/plain", filename: "upload.txt"}
      assert {:error, :forbidden} = Floors.put_file(worker, other.floor, upload)
    end
  end

  defp file_ownership_scope(_ctx) do
    %{scope: Accounts.scope_for_user(AcceptanceFixtures.user(:owner))}
  end

  defp hard_delete(scope, floor) do
    if Repo.exists?(from f in Floor, where: f.id == ^floor and is_nil(f.deleted_at)),
      do: assert({:ok, %{id: ^floor}} = ByID.delete_floor(scope, floor))

    deleted_at = DateTime.shift(DateTime.utc_now(), hour: -13)
    Repo.update_all(from(f in Floor, where: f.id == ^floor), set: [deleted_at: deleted_at])
    assert {:ok, ^floor} = CrossContext.hard_delete_floor(Scope.system(), floor)
    refute Repo.exists?(from f in Floor, where: f.id == ^floor)
  end

  describe "hard_delete_floor/2 and the Files of the Floor" do
    @describetag :tmp_dir
    setup :file_ownership_scope

    test "the same bytes on two Floors survive deleting one Floor", %{scope: scope, tmp_dir: dir} do
      upload = text_upload(dir, "shared")
      {:ok, %{id: first}} = CrossContext.create_floor(scope, %{"name" => "First"})
      {:ok, %{id: second}} = CrossContext.create_floor(scope, %{"name" => "Second"})

      assert {:ok, %{sha256: digest, id: first_id}} = Floors.put_file(scope, first, upload)
      assert {:ok, %{sha256: ^digest, id: second_id}} = Floors.put_file(scope, second, upload)
      assert first_id != second_id
      assert {:ok, %{id: ^first_id}} = Floors.put_file(scope, first, upload)

      hard_delete(scope, first)
      assert File.exists?(stored_file(digest))
      assert {:ok, _} = Floors.fetch_file(scope, second, digest, Work.attached_files(scope))

      hard_delete(scope, second)
      refute File.exists?(stored_file(digest))
    end

    test "deleting a Floor removes its Floor Files, Skills, Files and bytes", %{
      scope: scope,
      tmp_dir: dir
    } do
      {floor, digests} = floor_with_files(scope, dir, "Removed")
      file_ids = held_file_ids(floor)

      hard_delete(scope, floor)
      assert held_file_ids(floor) == []
      assert {:ok, %{}} == Files.get_files(Scope.system(), file_ids)
      for digest <- digests, do: refute(File.exists?(stored_file(digest)))
    end

    test "the next hard delete finishes an interrupted one", %{scope: scope, tmp_dir: dir} do
      {floor, digests} = floor_with_files(scope, dir, "Interrupted")
      file_ids = held_file_ids(floor)
      assert {:ok, %{id: ^floor}} = ByID.delete_floor(scope, floor)

      floor |> FloorsFiles.delete_floor_files() |> FloorsFiles.delete_files()
      assert [_skill_file] = held_file_ids(floor)

      hard_delete(scope, floor)
      assert held_file_ids(floor) == []
      assert {:ok, %{}} == Files.get_files(Scope.system(), file_ids)
      for digest <- digests, do: refute(File.exists?(stored_file(digest)))
    end

    test "the next hard delete finishes one interrupted after the Skills", %{
      scope: scope,
      tmp_dir: dir
    } do
      {floor, digests} = floor_with_files(scope, dir, "Halfway")
      file_ids = held_file_ids(floor)
      assert {:ok, %{id: ^floor}} = ByID.delete_floor(scope, floor)

      assert :ok = Revisions.delete_floor_skills(Scope.system(), floor)
      assert [_floor_file] = held_file_ids(floor)

      hard_delete(scope, floor)
      assert held_file_ids(floor) == []
      assert {:ok, %{}} == Files.get_files(Scope.system(), file_ids)
      for digest <- digests, do: refute(File.exists?(stored_file(digest)))
    end

    test "the hard delete removes shared bytes only when no other File uses them", %{
      scope: scope,
      tmp_dir: dir
    } do
      {:ok, %{id: floor, default_revision_id: revision}} =
        CrossContext.create_floor(scope, %{"name" => "Sharing"})

      {:ok, %{id: other}} = CrossContext.create_floor(scope, %{"name" => "Other"})
      shared = skill_upload(dir, "shared")

      assert %{sha256: digest} = put_skill_file!(scope, revision, "shared", shared)
      assert {:ok, %{sha256: ^digest}} = Floors.put_file(scope, floor, shared)
      assert {:ok, %{sha256: ^digest}} = Floors.put_file(scope, other, shared)

      hard_delete(scope, floor)
      assert File.exists?(stored_file(digest))

      hard_delete(scope, other)
      refute File.exists?(stored_file(digest))
    end

    test "the hard delete keeps the Skills of a Floor that is not deleted", %{
      scope: scope,
      tmp_dir: dir
    } do
      {floor, digests} = floor_with_files(scope, dir, "Live")
      file_ids = held_file_ids(floor)

      assert {:error, :not_found} = CrossContext.hard_delete_floor(Scope.system(), floor)
      assert held_file_ids(floor) == file_ids
      for digest <- digests, do: assert(File.exists?(stored_file(digest)))
    end
  end

  describe "floor_overview/2" do
    test "counts Revisions, Stations and open Work Orders" do
      scope = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
      floor = floor(scope, "Overview")
      {:ok, %{data: [group]}} = Revisions.list_groups(scope, floor.default_revision_id, %{})

      assert {:ok, _} =
               ByID.create_station(scope, floor.default_revision_id, %{
                 "group_id" => group.id,
                 "name" => "lead"
               })

      assert {:ok, _fork} = Revisions.fork_revision(scope, floor.default_revision_id)

      floor = Floors.get_floor!(scope, floor.id)
      assert {:ok, overview} = CrossContext.floor_overview(scope, floor)
      assert overview.name == "Overview"
      assert overview.default_revision_number == 1
      assert overview.revision_count == 2
      assert overview.station_count == 1
      assert overview.open == 0
    end
  end
end
