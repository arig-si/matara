defmodule Matara.AttachmentsFixtures do
  @moduledoc false

  import Ecto.Query
  import Matara.FloorsFixtures, only: [unique_floor_name: 1]
  import Matara.WorkFixtures, only: [submit_work_order: 2, worker_scope: 1]

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Floors
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Work
  alias Matara.Work.Projections
  alias Matara.Work.Views
  alias Matara.WorkSubscribers

  def attachments_floor(ctx) do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => unique_floor_name("Attached")})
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

  def submit_attached(ctx) do
    {:ok, work_order, _version} = submit_work_order(ctx.member, ctx.attrs)
    WorkSubscribers.settle(ctx.subscribers)
    root = work_order.root_work_item_id
    {work_order, root, worker_scope(root)}
  end

  def attachment_rows(work_item_id) do
    Repo.all(
      from a in Views.WorkItemAttachment,
        where: a.work_item_id == ^work_item_id,
        order_by: [a.kind, a.attempt, a.position],
        select: {a.kind, a.attempt, a.label, a.url, a.file_sha256}
    )
  end

  def readable?(scope, floor_id, sha256),
    do: match?({:ok, _}, Floors.fetch_file(scope, floor_id, sha256, Work.attached_files(scope)))

  defp put_file(scope, floor_id, dir, name) do
    path = Path.join(dir, name <> ".txt")
    File.write!(path, name)
    upload = %Plug.Upload{path: path, content_type: "text/plain", filename: name <> ".txt"}
    {:ok, %{sha256: sha256}} = Floors.put_file(scope, floor_id, upload)
    sha256
  end
end
