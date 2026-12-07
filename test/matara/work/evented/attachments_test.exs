defmodule Matara.Work.Evented.AttachmentsTest do
  use Matara.DataCase, async: true

  alias Matara.{AcceptanceFixtures, Accounts, CrossContext, EventStore, Floors, Revisions}
  alias Matara.Access.Scope
  alias Matara.Revisions.Revision
  alias Matara.Work.Evented
  alias Matara.Work.Evented.Codec
  alias Matara.Work.Events.{Attachment, WorkItemCreated, WorkItemReturned}
  alias Matara.Work.Views

  @moduletag :tmp_dir

  setup ctx do
    owner = Accounts.scope_for_user(AcceptanceFixtures.person(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.person(:member))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Attached"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    {:ok, lead} =
      Revisions.create_station(owner, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "lead"
      })

    {:ok, packer} =
      Revisions.create_station(owner, floor.default_revision_id, %{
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
      attrs: attrs
    }
  end

  defp put_file(scope, floor_id, dir, name) do
    path = Path.join(dir, name <> ".txt")
    File.write!(path, name)
    upload = %Plug.Upload{path: path, content_type: "text/plain", filename: name <> ".txt"}
    {:ok, %{sha256: sha256}} = Floors.put_file(scope, floor_id, upload)
    sha256
  end

  defp runner(work_item_id, station),
    do: %Scope{kind: :runner, subject_id: to_string(work_item_id), station_id: station.id}

  defp stored_events(work_order) do
    {:ok, recorded} = EventStore.read(to_string(work_order.id))
    Enum.map(recorded, &Codec.decode/1)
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
    {:ok, work_order} = Evented.submit_work_order(ctx.member, ctx.attrs)
    root = work_order.root_work_item_id
    {work_order, root, runner(root, ctx.lead)}
  end

  defp readable?(scope, floor_id, sha256),
    do: Floors.file_readable?(scope, floor_id, sha256, Evented.attached_files(scope))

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

      assert {:error, changeset} = Evented.submit_work_order(ctx.member, attrs)

      assert %{attachments: ["must be the SHA-256 digest of a File you can attach"]} =
               errors_on(changeset)

      refute Repo.get!(Revision, ctx.floor.default_revision_id).frozen
    end

    test "refuses attachments of the wrong shape", ctx do
      attrs = Map.put(ctx.attrs, "attachments", [%{"label" => "X"}])

      assert {:error, changeset} = Evented.submit_work_order(ctx.member, attrs)
      assert %{attachments: ["must specify either url or file_sha256"]} = errors_on(changeset)
    end
  end

  describe "reading Files through Work Items" do
    test "a runner reads and attaches the Files of its own Work Item", ctx do
      {_work_order, _root, supplier} = submit(ctx)
      stranger = runner(Matara.Work.Ids.new_work_item_id(), ctx.lead)

      assert readable?(supplier, ctx.floor.id, ctx.input)
      refute readable?(supplier, ctx.floor.id, ctx.other)
      refute readable?(stranger, ctx.floor.id, ctx.input)

      assert Evented.file_attachable?(supplier, ctx.floor.id, ctx.input)
      refute Evented.file_attachable?(supplier, ctx.floor.id, ctx.other)
      assert Evented.file_attachable?(ctx.member, ctx.floor.id, ctx.other)
      refute Evented.file_attachable?(ctx.member, ctx.floor.id, digest())
    end

    test "a person reads the Files attached to any Work Item", ctx do
      submit(ctx)

      assert {:ok, %{sha256: sha256}} =
               Floors.get_file(
                 ctx.member,
                 ctx.floor.id,
                 ctx.input,
                 Evented.attached_files(ctx.member)
               )

      assert sha256 == ctx.input
      refute readable?(ctx.member, ctx.floor.id, ctx.other)
    end
  end

  describe "get_input_file/3" do
    test "gives the supplier an input File of its Work Item", ctx do
      {_work_order, root, supplier} = submit(ctx)

      assert {:ok, %{sha256: sha256} = file} =
               Evented.get_input_file(supplier, to_string(root), String.upcase(ctx.input))

      assert sha256 == ctx.input

      assert {:ok, "input"} =
               Floors.stream_file(file, "", fn chunk, acc -> {:cont, acc <> chunk} end)

      assert {:error, :not_found} = Evented.get_input_file(supplier, root, ctx.other)
      assert {:error, {:forbidden, _}} = Evented.get_input_file(ctx.member, root, ctx.input)
      assert {:error, :not_found} = Evented.get_input_file(supplier, "nope", ctx.input)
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
               Evented.create_child_work_item(
                 supplier,
                 root,
                 Map.put(child, "attachments", [%{"label" => "X", "file_sha256" => ctx.other}])
               )

      assert {:error, %Ecto.Changeset{}} =
               Evented.create_child_work_item(supplier, root, Map.put(child, "attachments", "x"))

      assert {:ok, work_order} =
               Evented.create_child_work_item(
                 supplier,
                 root,
                 Map.put(child, "attachments", [
                   %{"label" => "Address", "file_sha256" => ctx.input}
                 ])
               )

      [child_id] = work_order.work_items[root].child_ids
      assert attachment_rows(child_id) == [{"input", 1, "Address", nil, ctx.input}]

      child_supplier = runner(child_id, ctx.packer)
      assert {:ok, %{sha256: _}} = Evented.get_input_file(child_supplier, child_id, ctx.input)
    end

    test "a supplier returns what it can read, and keeps reading it after a rejection", ctx do
      {work_order, root, supplier} = submit(ctx)
      {:ok, _} = Evented.commit_work_item(supplier, root, %{"understanding" => "I will"})

      returned = %{
        "result" => "Done",
        "attachments" => [
          %{"label" => "Address", "file_sha256" => ctx.input},
          %{"label" => "Photo", "url" => "https://example.com/photo"}
        ]
      }

      assert {:error, {:rule, "attachments[0].file_sha256 must be" <> _}} =
               Evented.return_work_item(supplier, root, %{
                 "result" => "Done",
                 "attachments" => [%{"label" => "X", "file_sha256" => ctx.other}]
               })

      assert {:ok, _} = Evented.return_work_item(supplier, root, returned)

      assert %WorkItemReturned{attachments: [%{file_sha256: input}, %{url: url}]} =
               List.last(stored_events(work_order))

      assert {input, url} == {ctx.input, "https://example.com/photo"}

      {:ok, _} = Evented.reject_work_item(ctx.member, root, %{"reason" => "Again"})
      assert {:ok, _} = Evented.return_work_item(supplier, root, returned)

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
