defmodule Matara.Work.UseCases.AttachmentsTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.EventStore
  alias Matara.Floors
  alias Matara.Revisions
  alias Matara.Revisions.Revision
  alias Matara.Work
  alias Matara.Work.Codec
  alias Matara.Work.Events.Attachment
  alias Matara.Work.Events.WorkItemCreated
  alias Matara.Work.Events.WorkItemReturned
  alias Matara.Work.Projections
  alias Matara.Work.Views
  alias Matara.WorkSubscribers

  @moduletag :tmp_dir

  setup ctx do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Attached"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    {:ok, lead} =
      ByID.create_station(owner, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "lead"
      })

    {:ok, packer} =
      ByID.create_station(owner, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "packer"
      })

    input = put_file(owner, floor.id, ctx.tmp_dir, "input")
    other = put_file(owner, floor.id, ctx.tmp_dir, "other")

    attrs = %{
      "floor_id" => floor.id,
      "title" => "Delivery",
      "request" => "Prepare the delivery",
      "budget_nano" => 100,
      "attachments" => [
        %{"label" => "Address", "file_sha256" => input},
        %{"label" => "Map", "url" => "https://example.com/map"}
      ]
    }

    %{
      owner: owner,
      member: member,
      floor: floor,
      lead: lead,
      packer: packer,
      input: input,
      other: other,
      attrs: attrs,
      subscribers: WorkSubscribers.start([Projections.Attachments.projection()])
    }
  end

  defp put_file(scope, floor_id, dir, name) do
    path = Path.join(dir, name <> ".txt")
    File.write!(path, name)
    upload = %Plug.Upload{path: path, content_type: "text/plain", filename: name <> ".txt"}
    {:ok, %{sha256: sha256}} = Floors.put_file(scope, floor_id, upload)
    sha256
  end

  defp runner(work_item_id), do: worker_scope(to_string(work_item_id))

  defp stored_events(work_order) do
    {:ok, recorded} = EventStore.read(to_string(work_order.id))

    recorded
    |> Enum.map(&Codec.decode/1)
    |> Enum.reject(&match?(%Matara.Work.Events.WorkItemWorkerAssigned{}, &1))
  end

  defp attachment_rows(work_item_id) do
    Repo.all(
      from a in Views.WorkItemAttachment,
        where: a.work_item_id == ^work_item_id,
        order_by: [a.kind, a.attempt, a.position],
        select: {a.kind, a.attempt, a.label, a.url, a.file_sha256}
    )
  end

  defp submit(ctx) do
    {:ok, work_order, _version} = Work.submit_work_order(ctx.member, ctx.attrs)
    WorkSubscribers.settle(ctx.subscribers)
    root = work_order.root_work_item_id
    {work_order, root, runner(root)}
  end

  defp readable?(scope, floor_id, sha256),
    do: match?({:ok, _}, Floors.fetch_file(scope, floor_id, sha256, Work.attached_files(scope)))

  describe "submit_work_order/3" do
    test "keeps references to what the member attached", ctx do
      {work_order, root, _supplier} = submit(ctx)

      assert [_, _, %WorkItemCreated{attachments: attachments}] = stored_events(work_order)

      assert attachments == [
               %Attachment{label: "Address", file_sha256: ctx.input},
               %Attachment{label: "Map", url: "https://example.com/map"}
             ]

      assert attachment_rows(root) == [
               {"input", 1, "Address", nil, ctx.input},
               {"input", 1, "Map", "https://example.com/map", nil}
             ]
    end

    test "refuses a File that is not on the Floor and keeps the Revision unfrozen", ctx do
      attrs = Map.put(ctx.attrs, "attachments", [%{"label" => "X", "file_sha256" => digest()}])

      assert {:error, changeset} = Work.submit_work_order(ctx.member, attrs)

      assert %{attachments: ["must be the SHA-256 digest of a File you can attach"]} =
               errors_on(changeset)

      refute Repo.get!(Revision, ctx.floor.default_revision_id).frozen
    end

    test "refuses attachments of the wrong shape", ctx do
      attrs = Map.put(ctx.attrs, "attachments", [%{"label" => "X"}])

      assert {:error, changeset} = Work.submit_work_order(ctx.member, attrs)
      assert %{attachments: ["must specify either url or file_sha256"]} = errors_on(changeset)
    end
  end

  describe "reading Files through Work Items" do
    test "a runner reads the Files of its own Work Item", ctx do
      {_work_order, _root, supplier} = submit(ctx)
      stranger = stranger_scope(Matara.Ids.new_work_item_id())

      assert readable?(supplier, ctx.floor.id, ctx.input)
      refute readable?(supplier, ctx.floor.id, ctx.other)
      refute readable?(stranger, ctx.floor.id, ctx.input)
    end

    test "a user reads the Files attached to any Work Item", ctx do
      submit(ctx)

      assert {:ok, %{sha256: sha256}} =
               Floors.fetch_file(
                 ctx.member,
                 ctx.floor.id,
                 ctx.input,
                 Work.attached_files(ctx.member)
               )

      assert sha256 == ctx.input
      refute readable?(ctx.member, ctx.floor.id, ctx.other)
    end
  end

  describe "fetch_input_file/3" do
    test "gives the supplier an input File of its Work Item", ctx do
      {_work_order, root, supplier} = submit(ctx)

      assert {:ok, %{sha256: sha256} = file} =
               Work.fetch_input_file(supplier, to_string(root), String.upcase(ctx.input))

      assert sha256 == ctx.input

      assert {:ok, "input"} =
               Floors.stream_file(file, "", fn chunk, acc -> {:cont, acc <> chunk} end)

      assert {:error, :not_found} = Work.fetch_input_file(supplier, root, ctx.other)
      assert {:error, {:forbidden, message}} = Work.fetch_input_file(ctx.member, root, ctx.input)
      assert message == "Only the Worker of Work Item #{root} can read the input Files of it."

      assert_raise Ecto.Query.CastError, fn ->
        Work.fetch_input_file(supplier, "nope", ctx.input)
      end
    end
  end

  describe "children and results" do
    test "a supplier attaches to a child what it can read", ctx do
      {_work_order, root, supplier} = submit(ctx)

      child = %{
        "title" => "Packing",
        "request" => "Pack it",
        "budget_nano" => 40,
        "supplier" => "packer"
      }

      assert {:error, {:rule, "attachments[0].file_sha256 must be" <> _}} =
               Work.create_child_work_item(
                 supplier,
                 root,
                 Map.put(child, "attachments", [%{"label" => "X", "file_sha256" => ctx.other}])
               )

      assert {:error, %Ecto.Changeset{}} =
               Work.create_child_work_item(supplier, root, Map.put(child, "attachments", "x"))

      assert {:ok, work_order, _version} =
               Work.create_child_work_item(
                 supplier,
                 root,
                 Map.put(child, "attachments", [
                   %{"label" => "Address", "file_sha256" => ctx.input}
                 ])
               )

      WorkSubscribers.settle(ctx.subscribers)
      [child_id] = work_order.work_items[root].child_ids
      assert attachment_rows(child_id) == [{"input", 1, "Address", nil, ctx.input}]

      child_supplier = runner(child_id)
      assert {:ok, %{sha256: _}} = Work.fetch_input_file(child_supplier, child_id, ctx.input)
    end

    test "a supplier returns what it can read, and keeps reading it after a rejection", ctx do
      {work_order, root, supplier} = submit(ctx)
      {:ok, _, _version} = Work.commit_work_item(supplier, root, %{"understanding" => "I will"})

      returned = %{
        "result" => "Done",
        "attachments" => [
          %{"label" => "Address", "file_sha256" => ctx.input},
          %{"label" => "Photo", "url" => "https://example.com/photo"}
        ]
      }

      assert {:error, {:rule, "attachments[0].file_sha256 must be" <> _}} =
               Work.return_work_item(supplier, root, %{
                 "result" => "Done",
                 "attachments" => [%{"label" => "X", "file_sha256" => ctx.other}]
               })

      assert {:ok, _, _version} = Work.return_work_item(supplier, root, returned)

      assert %WorkItemReturned{attachments: [%{file_sha256: input}, %{url: url}]} =
               List.last(stored_events(work_order))

      assert {input, url} == {ctx.input, "https://example.com/photo"}

      {:ok, _, _version} = Work.reject_work_item(ctx.member, root, %{"reason" => "Again"})
      assert {:ok, _, _version} = Work.return_work_item(supplier, root, returned)
      WorkSubscribers.settle(ctx.subscribers)

      assert [
               {"input", 1, _, _, _},
               {"input", 1, _, _, _},
               {"returned", 1, "Address", nil, _},
               {"returned", 1, "Photo", _, nil},
               {"returned", 2, "Address", nil, _},
               {"returned", 2, "Photo", _, nil}
             ] = attachment_rows(root)

      assert readable?(supplier, ctx.floor.id, ctx.input)
    end
  end

  defp digest, do: String.duplicate("f", 64)
end
