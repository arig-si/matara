defmodule Matara.Work.UseCases.WorkOrdersTest do
  use Matara.DataCase, async: true

  import Matara.AttachmentsFixtures

  alias Ecto.Query.CastError
  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Floors
  alias Matara.Ids
  alias Matara.Revisions
  alias Matara.Revisions.Revision
  alias Matara.Work
  alias Matara.Work.Events.Attachment
  alias Matara.Work.Events.WorkItemCreated
  alias Matara.Work.Events.WorkOrderCreated
  alias Matara.Work.Events.WorkOrderSubmitted
  alias Matara.Work.Text
  alias Matara.Work.Views
  alias Matara.Work.WorkOrder

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    viewer = Accounts.scope_for_user(AcceptanceFixtures.user(:viewer))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Work"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    {:ok, station} =
      ByID.create_station(owner, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "lead"
      })

    attrs = %{
      "floor_id" => floor.id,
      "title" => "Delivery",
      "request" => "Prepare the delivery",
      "budget_nano" => 100
    }

    %{
      owner: owner,
      member: member,
      viewer: viewer,
      floor: floor,
      group: group,
      station: station,
      attrs: attrs
    }
  end

  describe "submit_work_order/3" do
    test "submits a Work Order to its own stream", ctx do
      attrs = Map.put(ctx.attrs, "customer_email", ctx.member.user.email)

      assert {:ok, %WorkOrder{status: :submitted} = work_order, _version} =
               Work.submit_work_order(ctx.owner, attrs)

      assert TypeID.prefix(work_order.id) == Ids.work_order_prefix()
      assert TypeID.prefix(work_order.root_work_item_id) == Ids.work_item_prefix()
      assert work_order.revision_id == ctx.floor.default_revision_id
      assert work_order.customer_id == ctx.member.subject_id
      assert work_order.submitted_by_user_id == ctx.owner.subject_id
      assert %{station_id: station_id} = work_order.work_items[work_order.root_work_item_id]
      assert station_id == ctx.station.id

      assert [%WorkOrderCreated{}, %WorkOrderSubmitted{}, %WorkItemCreated{}] =
               stored_events(work_order)

      assert stored_work_order(work_order) == work_order
      assert Repo.get!(Revision, ctx.floor.default_revision_id).frozen
    end

    test "lets members submit and refuses others", ctx do
      assert {:ok, %WorkOrder{}, _version} = Work.submit_work_order(ctx.member, ctx.attrs)
      assert {:error, :forbidden} = Work.submit_work_order(ctx.viewer, ctx.attrs)
    end

    test "returns invalid input before freezing the Revision", ctx do
      assert {:error, %Ecto.Changeset{} = changeset} =
               Work.submit_work_order(ctx.member, Map.delete(ctx.attrs, "title"))

      assert %{title: ["can't be blank"]} = errors_on(changeset)
      refute Repo.get!(Revision, ctx.floor.default_revision_id).frozen
    end

    test "refuses a customer who is not a user", ctx do
      attrs = Map.put(ctx.attrs, "customer_id", Ecto.UUID.generate())

      assert {:error, changeset} = Work.submit_work_order(ctx.member, attrs)
      assert %{customer_id: ["must identify a user"]} = errors_on(changeset)
    end

    test "keeps the Revision unfrozen when a Profile is not available", ctx do
      attrs = Map.put(ctx.attrs, "profile", "missing")

      assert {:error, {:rule, "profile must name an available Profile" <> _}} =
               Work.submit_work_order(ctx.member, attrs)

      refute Repo.get!(Revision, ctx.floor.default_revision_id).frozen
    end

    test "keeps the Revision unfrozen when a Station needs an Extension that is not registered",
         ctx do
      {:ok, _} =
        ByID.create_station(ctx.owner, ctx.floor.default_revision_id, %{
          "group_id" => ctx.group.id,
          "name" => "aa",
          "extensions" => %{"com.example.tickets" => %{}}
        })

      assert {:error,
              {:rule,
               "Station aa requires Extension com.example.tickets, which is not registered."}} =
               Work.submit_work_order(ctx.member, ctx.attrs)

      refute Repo.get!(Revision, ctx.floor.default_revision_id).frozen
    end

    test "keeps the Revision unfrozen when a Station needs a Floor secret that is not set", ctx do
      {:ok, _} =
        ByID.create_station(ctx.owner, ctx.floor.default_revision_id, %{
          "group_id" => ctx.group.id,
          "name" => "sales",
          "mcp_servers" => [
            %{
              "name" => "crm",
              "url" => "http://host.docker.internal:8787/mcp",
              "headers" => %{"Authorization" => %{"secret" => "crm-token"}}
            }
          ]
        })

      assert {:error, {:rule, "Station sales requires Floor secret crm-token, which is not set."}} =
               Work.submit_work_order(ctx.member, ctx.attrs)

      refute Repo.get!(Revision, ctx.floor.default_revision_id).frozen

      {:ok, _} = Floors.set_secret(ctx.owner, ctx.floor.id, "crm-token", "Bearer fixture")
      assert {:ok, %WorkOrder{}, _version} = Work.submit_work_order(ctx.member, ctx.attrs)

      secret = Floors.get_secret!(ctx.owner, ctx.floor.id, "crm-token")
      {:ok, _} = Floors.delete_secret(ctx.owner, secret)
      assert {:error, {:rule, _}} = Work.submit_work_order(ctx.member, ctx.attrs)
    end
  end

  describe "get_work_order/2" do
    test "reads the submitted Work Order and its root Work Item back from the views", ctx do
      attrs =
        Map.merge(ctx.attrs, %{
          "customer_email" => ctx.member.user.email,
          "due_on" => "2026-12-31",
          "acceptance" => "Delivered"
        })

      {:ok, submitted, _version} = Work.submit_work_order(ctx.member, attrs)
      id = submitted.id
      root_id = submitted.root_work_item_id
      floor_id = ctx.floor.id
      revision_id = ctx.floor.default_revision_id
      customer_id = ctx.member.subject_id
      station_id = ctx.station.id

      assert %Views.WorkOrder{
               id: ^id,
               floor_id: ^floor_id,
               revision_id: ^revision_id,
               customer_id: ^customer_id,
               due_on: ~D[2026-12-31],
               status: "submitted",
               submitted_by_user_id: submitted_by,
               root_work_item_id: ^root_id,
               root_work_item: %Views.WorkItem{
                 id: ^root_id,
                 work_order_id: ^id,
                 station_id: ^station_id,
                 title: "Delivery",
                 request_text: %Text{body: "Prepare the delivery"},
                 acceptance_text: %Text{body: "Delivered"},
                 budget_nano: 100
               }
             } = Work.get_work_order!(ctx.owner, to_string(id))

      assert submitted_by == ctx.member.subject_id
      assert %Views.WorkOrder{id: ^id} = Work.get_work_order!(ctx.viewer, id)
    end

    test "lets a runner see the Work Order of its own Work Item only", ctx do
      {:ok, submitted, _version} = Work.submit_work_order(ctx.member, ctx.attrs)
      {:ok, other, _version} = Work.submit_work_order(ctx.member, ctx.attrs)
      runner = worker_scope(submitted.root_work_item_id)

      assert %Views.WorkOrder{} = Work.get_work_order!(runner, submitted.id)

      for id <- [other.id, missing_work_order_id()] do
        assert_raise Ecto.NoResultsError, fn -> Work.get_work_order!(runner, id) end
      end

      assert {:error, :not_found} = Work.list_history(runner, other.id, %{})
    end

    test "is not found for an unknown Work Order id and raises a cast error for a malformed one",
         ctx do
      {:ok, submitted, _version} = Work.submit_work_order(ctx.member, ctx.attrs)

      for id <- [Ids.new_work_order_id(), Ecto.UUID.generate()] do
        assert_raise Ecto.NoResultsError, fn -> Work.get_work_order!(ctx.owner, id) end
      end

      for id <- [submitted.root_work_item_id, "x"] do
        assert_raise CastError, fn -> Work.get_work_order!(ctx.owner, id) end
      end
    end
  end

  describe "list_work_orders/2" do
    setup ctx do
      {:ok, one, _version} = Work.submit_work_order(ctx.member, ctx.attrs)
      {:ok, two, _version} = Work.submit_work_order(ctx.member, ctx.attrs)
      [first, second] = Enum.sort_by([one, two], &TypeID.uuid_bytes(&1.id))
      %{first: first, second: second}
    end

    defp ids(%{data: data}), do: Enum.map(data, & &1.id)

    test "lists Work Orders with their root Work Item in id order", ctx do
      assert {:ok, %{data: [first, second], next_after: nil}} =
               Work.list_work_orders(ctx.owner, %{"floor_id" => ctx.floor.id})

      assert first.id == ctx.first.id

      assert %Views.WorkItem{
               title: "Delivery",
               request_text: %Text{body: "Prepare the delivery"},
               acceptance_text: nil
             } = first.root_work_item

      assert second.id == ctx.second.id

      assert {:ok, page} =
               Work.list_work_orders(ctx.viewer, %{
                 "floor_id" => ctx.floor.id,
                 "order" => "desc"
               })

      assert ids(page) == [ctx.second.id, ctx.first.id]
    end

    test "filters by floor", ctx do
      {:ok, other_floor} =
        CrossContext.create_floor(ctx.owner, %{"name" => "Work without orders"})

      assert {:ok, %{data: []}} =
               Work.list_work_orders(ctx.owner, %{"floor_id" => other_floor.id})
    end

    test "pages after a cursor", ctx do
      assert {:ok, %{data: [_], next_after: cursor} = page} =
               Work.list_work_orders(ctx.owner, %{"floor_id" => ctx.floor.id, "limit" => 1})

      assert ids(page) == [ctx.first.id]
      assert cursor == to_string(ctx.first.id)

      assert {:ok, page} =
               Work.list_work_orders(ctx.owner, %{
                 "floor_id" => ctx.floor.id,
                 "limit" => 1,
                 "after" => cursor
               })

      assert ids(page) == [ctx.second.id]

      assert {:error, %Ecto.Changeset{}} =
               Work.list_work_orders(ctx.owner, %{"after" => Ecto.UUID.generate()})
    end

    test "refuses a runner", ctx do
      runner = worker_scope(ctx.first.root_work_item_id)

      assert {:error, {:forbidden, "Only a user can list Work Orders."}} =
               Work.list_work_orders(runner, %{})
    end
  end

  defp profile_floor(_ctx) do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Profiles"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    {:ok, _station} =
      ByID.create_station(owner, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "lead",
        "profiles" => [profile("default", true), profile("large", false)]
      })

    {:ok, work_order, _version} =
      Work.submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Prepare the delivery",
        "budget_nano" => 100
      })

    root = work_order.root_work_item_id

    %{member: member, root: root, floor_id: floor.id}
  end

  defp profile(name, recommended?) do
    %{
      "name" => name,
      "harness" => "codex",
      "model" => "example",
      "when" => "When #{name}",
      "recommended" => recommended?
    }
  end

  defp submit(ctx, attrs) do
    Work.submit_work_order(
      ctx.member,
      Map.merge(
        %{
          "floor_id" => ctx.floor_id,
          "title" => "Delivery",
          "request" => "Prepare the delivery",
          "budget_nano" => 100
        },
        attrs
      )
    )
  end

  describe "submit_work_order/3 with a Profile" do
    setup :profile_floor

    test "a Work Item gets the recommended Profile when none is named", ctx do
      assert %{profile: "default"} = Repo.get!(Views.WorkItem, ctx.root)
    end

    test "a Work Item gets the Profile named when it is created, and keeps it", ctx do
      assert {:ok, work_order, _version} = submit(ctx, %{"profile" => "large"})
      assert %{profile: "large"} = Repo.get!(Views.WorkItem, work_order.root_work_item_id)
    end

    test "refuses a Profile the Station does not have", ctx do
      assert {:error, {:rule, "profile must name an available Profile" <> _}} =
               submit(ctx, %{"profile" => "missing"})
    end
  end

  describe "submit_work_order/3 with attachments" do
    @describetag :tmp_dir
    setup :attachments_floor

    test "keeps references to what the member attached", ctx do
      {work_order, root, _supplier} = submit_attached(ctx)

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

  defp digest, do: String.duplicate("f", 64)
end
