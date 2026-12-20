defmodule Matara.HandoffJourneyTest do
  use Matara.DataCase, async: true

  import Matara.CrossContext, only: [authenticate_token: 1]

  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.AccountsFixtures
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.EventStore
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Runtime
  alias Matara.Work
  alias Matara.Work.Codec
  alias Matara.Work.Events.WorkItemSpendReported
  alias Matara.WorkSubscribers
  alias MataraWeb.Shared.Views.WorkItem

  test "a customer and supplier hand off, pause, reject and finish with open descendants" do
    subscribers = WorkSubscribers.start()

    customer =
      AccountsFixtures.user_fixture() |> Ecto.Changeset.change(role: :owner) |> Repo.update!()

    customer = Accounts.scope_for_user(customer)
    {:ok, floor} = CrossContext.create_floor(customer, %{"name" => "Handoff journey"})
    {:ok, %{data: [group]}} = Revisions.list_groups(customer, floor.default_revision_id, %{})
    _supplier = station(customer, floor.default_revision_id, group.id, "supplier")
    helper = station(customer, floor.default_revision_id, group.id, "helper")

    assert {:ok, order, _version} =
             Work.submit_work_order(customer, %{
               "floor_id" => floor.id,
               "title" => "Delivery",
               "request" => " ",
               "budget_nano" => 100,
               "attachments" => [%{"label" => "Scope", "url" => "https://example.com/scope"}]
             })

    root = to_string(order.root_work_item_id)
    order_id = to_string(order.id)

    assert {:ok, %{token: token}} = mint_worker_token(root)
    assert {:ok, runner} = authenticate_token(token)

    assert {:error, {:forbidden, _}} =
             Work.act(customer, root, "commit", %{"understanding" => "Ready"})

    assert {:ok, %{state: "pushed_back", push_back_count: 1}} =
             Work.act(runner, root, "push_back", %{"reasons" => "Please clarify"})

    assert {:ok, child} =
             Work.create_child(runner, root, %{
               "supplying_station_id" => helper.id,
               "title" => "Investigate",
               "request" => "Check the inputs",
               "budget_nano" => 50
             })

    assert {:ok, %{state: "in_handoff", push_back_count: 1}} =
             Work.act(customer, root, "amend", %{"reply" => "Updated", "request" => "Deliver"})

    assert {:ok, _} = Work.act(runner, root, "commit", %{"understanding" => "Ready"})

    assert {:ok, _, _version} =
             Work.report_spend(runner, root, %{
               "amount_nano" => 100,
               "input_tokens" => 3,
               "model" => "example-model"
             })

    assert %{state: "paused", spent_nano: 100, own_spend_nano: 100} = item(customer, root)

    assert [%{amount_nano: 100, input_tokens: 3, output_tokens: nil, model: "example-model"}] =
             for(%WorkItemSpendReported{} = event <- events(order_id), do: event)

    assert %{state: "in_handoff"} = item(customer, child.id)

    assert {:ok, %{state: "in_work"}} =
             Work.act(customer, root, "change_budget", %{"delta_nano" => 1})

    assert {:ok, %{session: %{"status" => "gave_up"}}} =
             Runtime.report_session(Scope.system(), root, %{
               "status" => "gave_up",
               "reason" => "Stuck",
               "run" => 1
             })

    WorkSubscribers.settle(subscribers)

    assert %{blockers: [%{reason: "gave_up"}]} = item(customer, root)

    assert {:ok, _} = CrossContext.act_on_item(customer, root, "retry", %{})
    WorkSubscribers.settle(subscribers)
    assert %{blockers: []} = item(customer, root)

    attachment = %{"label" => "Result", "url" => "https://example.com/result"}

    assert {:ok, _} =
             Work.act(runner, root, "return", %{
               "result" => "Delivered",
               "attachments" => [attachment]
             })

    WorkSubscribers.settle(subscribers)

    assert %{state: "in_review", returned_attempt: 1, returned_attachments: [returned]} =
             item(customer, root)

    assert %{label: "Result", url: "https://example.com/result"} = returned

    assert {:ok, _} = Work.act(customer, root, "reject", %{"reason" => "One more pass"})

    assert %{
             state: "in_work",
             attempt: 2,
             returned_attempt: 1,
             result: "Delivered",
             commitment: "Ready"
           } = item(customer, root)

    WorkSubscribers.settle(subscribers)

    assert {:ok, %{data: [rejection]}} =
             CrossContext.list_history(customer, order_id, %{"kind" => "rejected"})

    assert %{detail: %{"attempt" => 1}, reason_text: %{body: "One more pass"}} = rejection

    assert {:ok, _} = Work.act(runner, root, "return", %{"result" => "Delivered again"})
    assert {:ok, %{state: "accepted"}} = Work.act(customer, root, "accept", %{})
    assert %{state: "in_handoff"} = item(customer, child.id)
    assert %{state: "accepted"} = item(customer, root)
  end

  test "an Owner can retry a blocked child" do
    subscribers = WorkSubscribers.start()
    owner = Accounts.scope_for_user(Matara.AcceptanceFixtures.user(:owner))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Retry blocked child"})
    revision = floor.default_revision_id
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, revision, %{})
    station(owner, revision, group.id, "lead")
    build = station(owner, revision, group.id, "build")

    attrs = %{"title" => "Build", "request" => "Build", "budget_nano" => 100}

    {:ok, %{root_work_item_id: root}, _version} =
      Work.submit_work_order(owner, Map.put(attrs, "floor_id", floor.id))

    root = to_string(root)
    {:ok, %{token: parent_token}} = mint_worker_token(root)
    {:ok, parent} = authenticate_token(parent_token)

    {:ok, child} =
      Work.create_child(parent, root, Map.put(attrs, "supplying_station_id", build.id))

    assert {:ok, %{blocker: %{"reason" => "crashes"}}} =
             Runtime.report_state(Scope.system(), child.id, %{
               "value" => "crashed",
               "crashes" => 3
             })

    WorkSubscribers.settle(subscribers)
    assert %{blockers: [%{reason: "crashes"}]} = item(owner, child.id)
    assert {:ok, _} = CrossContext.act_on_item(owner, to_string(child.id), "retry", %{})
    WorkSubscribers.settle(subscribers)
    assert %{blockers: []} = item(owner, child.id)
  end

  defp item(scope, id) do
    assert item = Work.get_work_item!(scope, id)
    WorkItem.summary(item)
  end

  defp events(stream) do
    {:ok, recorded} = EventStore.read(stream)
    Enum.map(recorded, &Codec.decode/1)
  end

  defp station(owner, revision_id, group_id, name) do
    assert {:ok, station} =
             ByID.create_station(owner, revision_id, %{
               "group_id" => group_id,
               "name" => name
             })

    station
  end
end
