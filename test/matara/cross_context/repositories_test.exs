defmodule Matara.CrossContext.RepositoriesTest do
  use Matara.DataCase, async: false

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Environment
  alias Matara.EventStore
  alias Matara.Files.Storage
  alias Matara.Floors
  alias Matara.Ids
  alias Matara.Revisions
  alias Matara.Work
  alias Matara.Work.Codec
  alias Matara.Work.Events.Attachment
  alias Matara.Work.Events.WorkItemReturned
  alias Matara.Work.Projections
  alias Matara.Work.Views
  alias Matara.WorkSubscribers

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    previous = System.get_env("MATARA_DATA_DIR")
    System.put_env("MATARA_DATA_DIR", Path.join(dir, "files"))

    on_exit(fn ->
      if previous,
        do: System.put_env("MATARA_DATA_DIR", previous),
        else: System.delete_env("MATARA_DATA_DIR")
    end)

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
      Work.submit_work_order(member, %{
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
      supplier: runner(root)
    }
  end

  defp runner(work_item_id), do: worker_scope(to_string(work_item_id))

  defp create(ctx, attrs), do: CrossContext.create_repository(ctx.supplier, ctx.root, attrs)

  defp git_dirs(ctx), do: Path.wildcard(Path.join([ctx.dir, "files", "git", "*.git"]))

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

  defp stored_events(work_order) do
    {:ok, recorded} = EventStore.read(to_string(work_order.id))

    recorded
    |> Enum.map(&Codec.decode/1)
    |> Enum.reject(&match?(%Matara.Work.Events.WorkItemWorkerAssigned{}, &1))
  end

  describe "create_repository/3" do
    test "the supplier creates a Repository and its History entry", ctx do
      assert {:ok, repository} = create(ctx, %{"name" => "app", "deliverable" => true})
      assert %{name: "app", deliverable: true} = repository
      assert repository.work_order_id == to_string(ctx.work_order.id)
      assert [_] = git_dirs(ctx)

      assert [entry] =
               Repo.all(
                 from entry in Views.WorkOrderHistoryEntry,
                   where: entry.kind == "repository_created"
               )

      assert entry.work_item_id == ctx.root

      assert entry.detail == %{
               "repository_id" => repository.id,
               "name" => "app",
               "deliverable" => true
             }
    end

    test "a second Repository of the same name is refused and leaves no storage", ctx do
      assert {:ok, _} = create(ctx, %{"name" => "app"})
      assert {:error, changeset} = create(ctx, %{"name" => "app"})
      assert %{name: ["has already been taken"]} = errors_on(changeset)
      assert [_] = git_dirs(ctx)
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

      {:ok, _, _version} = Work.cancel_work_item(ctx.member, ctx.root, %{"reason" => "Stop"})

      assert {:error, {:rule, "Work Item " <> _}} = create(ctx, %{"name" => "app"})
      assert git_dirs(ctx) == []
    end

    test "refuses an invalid name or deliverable", ctx do
      assert {:error, changeset} = create(ctx, %{"name" => "../app"})
      assert %{name: ["has invalid format"]} = errors_on(changeset)
      assert {:error, changeset} = create(ctx, %{"name" => "app", "deliverable" => "yes"})
      assert %{deliverable: ["must be a boolean"]} = errors_on(changeset)
    end
  end

  describe "list_repositories/3 and access_repository/4" do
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
      assert {:error, {:forbidden, _}} = CrossContext.list_repositories(stranger, id, %{})

      assert {:error, :not_found} =
               CrossContext.list_repositories(stranger, missing_work_order_id(), %{})
    end

    test "users and runners fetch, and only runners push", ctx do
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

    test "refuses a runner of another Work Order, and is not found for a missing one", ctx do
      id = to_string(ctx.work_order.id)
      stranger = stranger_scope(Ids.new_work_item_id())

      assert {:error, {:forbidden, message}} =
               CrossContext.access_repository(stranger, id, "app", "receive-pack")

      assert message ==
               "Only the Worker of a Work Item of Work Order #{id} can push to its Repositories."

      assert {:error, {:forbidden, _}} =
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

  def with_uploads(uploads, [root: root], record) do
    result = Storage.Disk.with_uploads(uploads, [], record)
    send(self(), {:finishing_upload, Repo.get!(Views.WorkItem, root).state})
    result
  end

  describe "returning the root Work Item" do
    test "finishes uploading bundles before returning the Work Item", ctx do
      {:ok, app} = create(ctx, %{"name" => "app", "deliverable" => true})
      commit(ctx, app.id, "app")

      {:ok, _, _version} =
        Work.commit_work_item(ctx.supplier, ctx.root, %{"understanding" => "I will"})

      previous = Application.get_env(:matara, :file_storage)
      Application.put_env(:matara, :file_storage, {__MODULE__, [root: ctx.root]})

      on_exit(fn ->
        if previous,
          do: Application.put_env(:matara, :file_storage, previous),
          else: Application.delete_env(:matara, :file_storage)
      end)

      assert {:ok, _, _version} =
               Work.return_work_item(ctx.supplier, ctx.root, %{"result" => "Done"})

      assert_received {:finishing_upload, "in_work"}
      assert Repo.get!(Views.WorkItem, ctx.root).state == "in_review"
    end

    test "attaches a bundle of each deliverable Repository with commits", ctx do
      {:ok, app} = create(ctx, %{"name" => "app", "deliverable" => true})
      {:ok, _} = create(ctx, %{"name" => "empty", "deliverable" => true})
      {:ok, notes} = create(ctx, %{"name" => "notes"})
      commit(ctx, app.id, "app")
      commit(ctx, notes.id, "notes")

      {:ok, _, _version} =
        Work.commit_work_item(ctx.supplier, ctx.root, %{"understanding" => "I will"})

      assert {:ok, _, _version} =
               Work.return_work_item(ctx.supplier, ctx.root, %{
                 "result" => "Done",
                 "attachments" => [%{"label" => "Photo", "url" => "https://example.com/photo"}]
               })

      assert %WorkItemReturned{
               attachments: [%Attachment{label: "Photo"}],
               bundles: [%Attachment{label: "app.bundle", file_sha256: sha256}]
             } = List.last(stored_events(ctx.work_order))

      [Projections.Attachments.projection()]
      |> WorkSubscribers.start()
      |> WorkSubscribers.settle()

      assert {:ok, %{sha256: ^sha256}} =
               Floors.get_file(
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
        Work.create_child_work_item(ctx.supplier, ctx.root, %{
          "title" => "Packing",
          "request" => "Pack it",
          "budget_nano" => 40,
          "supplier" => "packer"
        })

      [child] = work_order.work_items[ctx.root].child_ids
      child_supplier = runner(child)

      {:ok, _, _version} =
        Work.commit_work_item(child_supplier, child, %{"understanding" => "I will"})

      {:ok, _, _version} = Work.return_work_item(child_supplier, child, %{"result" => "Packed"})

      assert %WorkItemReturned{bundles: []} = List.last(stored_events(ctx.work_order))
    end
  end
end
