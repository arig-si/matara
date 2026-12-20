defmodule Matara.Work.UseCases.AsksTest do
  use Matara.DataCase, async: true

  alias Ecto.Query.CastError
  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.EventStore
  alias Matara.Ids
  alias Matara.Revisions
  alias Matara.Work
  alias Matara.Work.Codec
  alias Matara.Work.Events.AskAnswered
  alias Matara.Work.Events.AskAsked
  alias Matara.Work.Events.AskClosed
  alias Matara.Work.Events.WorkItemAccepted
  alias Matara.Work.Events.WorkItemCancelled
  alias Matara.Work.Events.WorkItemCommitted
  alias Matara.Work.Events.WorkItemCreated
  alias Matara.Work.Events.WorkItemReturned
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

  defp stored_events(work_order) do
    {:ok, recorded} = EventStore.read(to_string(work_order.id))

    recorded
    |> Enum.map(&Codec.decode/1)
    |> Enum.reject(&match?(%Matara.Work.Events.WorkItemWorkerAssigned{}, &1))
  end

  defp runner(work_item_id), do: worker_scope(to_string(work_item_id))

  describe "asks" do
    setup ctx do
      {:ok, _} =
        ByID.create_station(ctx.owner, ctx.floor.default_revision_id, %{
          "group_id" => ctx.station.group_id,
          "name" => "packer"
        })

      {:ok, submitted, _version} = Work.submit_work_order(ctx.member, ctx.attrs)
      root = submitted.root_work_item_id
      supplier = runner(root)

      {:ok, work_order, _version} =
        Work.create_child_work_item(supplier, root, %{
          "title" => "Packing",
          "request" => "Pack it",
          "budget_nano" => 40,
          "supplier" => "packer"
        })

      [child] = work_order.work_items[root].child_ids

      %{
        submitted: submitted,
        root: root,
        child: child,
        supplier: supplier,
        packer: runner(child)
      }
    end

    defp ask(runner, work_item_id, text, attrs \\ %{}) do
      {:ok, ask} = Work.post_ask(runner, work_item_id, Map.put(attrs, "text", text))
      to_string(ask.id)
    end

    defp ask_view(id),
      do:
        Views.Ask
        |> Repo.get!(id |> Ids.parse_ask_id() |> elem(1))
        |> Repo.preload([:text, :answer_text])

    test "asks the member, who answers by the Ask's id alone", ctx do
      ask_id = ask(ctx.supplier, ctx.root, "Which door?", %{"wait" => true})
      member_id = ctx.member.subject_id

      assert %{state: :open, asked_to_kind: :user, asked_to_id: ^member_id, wait: true} =
               ask_view(ask_id)

      assert {:error, {:forbidden, message}} =
               Work.answer_ask(ctx.viewer, ask_id, %{"answer" => "Back"})

      assert message == "Ask #{ask_id} is not addressed to you."

      assert {:ok, _, _version} =
               Work.answer_ask(ctx.member, ask_id, %{"answer" => "The back door"})

      assert %{
               state: :answered,
               text: %Text{body: "Which door?"},
               answer_text: %Text{body: "The back door"},
               answered_by_user_id: ^member_id
             } = ask_view(ask_id)

      assert {:error, {:rule, "Ask " <> _}} =
               Work.answer_ask(ctx.member, ask_id, %{"answer" => "Again"})

      assert [_, _, _, _, %AskAsked{}, %AskAnswered{}] = events = stored_events(ctx.submitted)

      assert map_size(Enum.reduce(events, %WorkOrder{}, &WorkOrder.apply_event(&2, &1)).asks) ==
               1
    end

    test "lets the runners of a parent and a child ask each other and the child asks about it",
         ctx do
      incoming = ask(ctx.supplier, ctx.child, "Size?")

      assert {:error, {:forbidden, _}} =
               Work.answer_ask(ctx.supplier, incoming, %{"answer" => "Large"})

      about_it =
        ask(ctx.packer, ctx.child, "The customer asks the size", %{"regarding_id" => incoming})

      assert %{asked_to_kind: :station, regarding_id: regarding_id} = ask_view(about_it)
      assert to_string(regarding_id) == incoming

      assert {:ok, _, _version} = Work.answer_ask(ctx.supplier, about_it, %{"answer" => "Large"})
      assert {:ok, _, _version} = Work.answer_ask(ctx.packer, incoming, %{"answer" => "Large"})
      assert %{state: :answered} = ask_view(incoming)
    end

    test "refuses callers who may not ask, unknown Work Item and Ask ids, and malformed Ask ids",
         ctx do
      assert {:error, {:forbidden, message}} =
               Work.post_ask(ctx.member, ctx.root, %{"text" => "Hi"})

      assert message ==
               "Only the Worker of Work Item #{ctx.root} or the Worker of its parent can ask about it."

      assert {:error, {:forbidden, _}} = Work.post_ask(ctx.packer, ctx.root, %{"text" => "Hi"})
      assert {:error, %Ecto.Changeset{}} = Work.post_ask(ctx.supplier, ctx.root, %{})

      assert_raise CastError, fn ->
        Work.post_ask(ctx.supplier, ctx.submitted.id, %{"text" => "Hi"})
      end

      assert {:error, :not_found} =
               Work.post_ask(ctx.supplier, Ids.new_work_item_id(), %{"text" => "Hi"})

      assert {:error, :not_found} =
               Work.answer_ask(ctx.member, to_string(Ids.new_ask_id()), %{"answer" => "A"})

      assert_raise CastError, fn -> Work.answer_ask(ctx.member, "nope", %{"answer" => "A"}) end
      assert length(stored_events(ctx.submitted)) == 4
    end

    test "closes the open Asks of the Work Items it accepts or cancels", ctx do
      on_child = ask(ctx.packer, ctx.child, "Box?")
      on_root = ask(ctx.supplier, ctx.root, "Door?")

      {:ok, _, _version} =
        Work.commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})

      {:ok, _, _version} = Work.return_work_item(ctx.packer, ctx.child, %{"result" => "Packed"})
      {:ok, _, _version} = Work.accept_work_item(ctx.supplier, ctx.child, %{})

      assert %{state: :closed, close_reason: :accepted} = ask_view(on_child)
      assert %{state: :open} = ask_view(on_root)

      {:ok, _, _version} = Work.cancel_work_item(ctx.member, ctx.root, %{})
      assert %{state: :closed, close_reason: :cancelled} = ask_view(on_root)

      assert [
               _,
               _,
               _,
               %WorkItemCreated{},
               %AskAsked{},
               %AskAsked{},
               %WorkItemCommitted{},
               %WorkItemReturned{},
               %WorkItemAccepted{},
               %AskClosed{reason: :accepted},
               %WorkItemCancelled{},
               %AskClosed{reason: :cancelled}
             ] = stored_events(ctx.submitted)
    end

    test "lists a Work Order's Asks to a user, and refuses a runner",
         ctx do
      on_root = ask(ctx.supplier, ctx.root, "Door?")
      on_child = ask(ctx.supplier, ctx.child, "Size?")
      box = ask(ctx.packer, ctx.child, "Box?")
      ids = Enum.sort([on_root, on_child, box])
      {:ok, other, _version} = Work.submit_work_order(ctx.member, ctx.attrs)
      other_supplier = runner(other.root_work_item_id)
      {:ok, _} = Work.post_ask(other_supplier, other.root_work_item_id, %{"text" => "Elsewhere"})

      assert {:ok, %{data: asks, next_after: nil}} =
               Work.list_asks(ctx.member, ctx.submitted.id, %{})

      assert Enum.map(asks, &to_string(&1.id)) == ids
      assert asks |> Enum.map(& &1.text.body) |> Enum.sort() == ["Box?", "Door?", "Size?"]
      assert Enum.all?(asks, &is_nil(&1.answer_text))

      assert {:ok, %{data: [first, second], next_after: cursor}} =
               Work.list_asks(ctx.owner, to_string(ctx.submitted.id), %{"limit" => "2"})

      assert {:ok, %{data: [third], next_after: nil}} =
               Work.list_asks(ctx.owner, ctx.submitted.id, %{"after" => cursor})

      assert Enum.map([first, second, third], &to_string(&1.id)) == ids

      assert {:error, {:forbidden, message}} = Work.list_asks(ctx.packer, ctx.submitted.id, %{})
      assert message == "Only a user can list the Asks of Work Order #{ctx.submitted.id}."
      assert {:error, :not_found} = Work.list_asks(ctx.packer, missing_work_order_id(), %{})

      assert_raise CastError, fn -> Work.list_asks(ctx.member, "nope", %{}) end

      assert {:error, {:forbidden, message}} =
               Work.list_addressed_open_asks(ctx.packer, ctx.submitted.id, %{})

      assert message =~ "Only a user can list the open Asks of Work Order"

      assert {:error, :not_found} =
               Work.list_addressed_open_asks(ctx.packer, missing_work_order_id(), %{})
    end
  end
end
