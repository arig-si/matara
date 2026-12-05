defmodule Matara.HandoffJourneyTest do
  use Matara.DataCase, async: true

  import Matara.CrossContext, only: [authenticate_token: 1]
  alias Matara.{Accounts, AccountsFixtures, CrossContext, Repo, Revisions, Work}
  alias Matara.Work.{Rejection, Run, SpendReport}

  test "a customer and supplier hand off, pause, reject and finish with open descendants" do
    customer =
      AccountsFixtures.user_fixture() |> Ecto.Changeset.change(role: :owner) |> Repo.update!()

    customer = Accounts.scope_for_user(customer)
    {:ok, floor} = CrossContext.create_floor(customer, %{"name" => "Handoff journey"})
    {:ok, %{data: [group]}} = Revisions.list_groups(customer, floor.default_revision_id, %{})
    _supplier = station(customer, floor.default_revision_id, group.id, "supplier")
    helper = station(customer, floor.default_revision_id, group.id, "helper")

    assert {:ok, order} =
             Work.submit_order(customer, %{
               "floor_id" => floor.id,
               "title" => "Delivery",
               "request" => " ",
               "budget_nano" => 100,
               "attachments" => [%{"label" => "Scope", "url" => "https://example.com/scope"}]
             })

    root = order.root_item_id

    assert {:ok, %{token: runtime_token}} =
             Accounts.issue_runtime_token(customer.user.email)

    assert {:ok, runtime} = authenticate_token(runtime_token)
    assert {:ok, %{token: token}} = Matara.Work.RunnerTokens.mint(runtime, root, %{"run" => 1})
    assert {:ok, runner} = authenticate_token(token)

    assert {:error, :forbidden} =
             Work.act(customer, root, "commit", %{"understanding" => "Ready"})

    assert {:ok, %{state: "pushed_back", push_back_count: 1, current_station_id: nil}} =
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

    assert {:ok, %{state: "paused", spent_nano: 100, own_spend_nano: 100}} =
             Work.report_spend(runner, root, %{
               "amount_nano" => 100,
               "input_tokens" => 3,
               "model" => "example-model"
             })

    assert [%{amount_nano: 100, input_tokens: 3, output_tokens: nil, model: "example-model"}] =
             Repo.all(from report in SpendReport, where: report.item_id == ^root)

    assert {:ok, %{state: "in_handoff"}} = Work.get_item(customer, child.id)

    assert {:ok, %{state: "in_work"}} =
             Work.act(customer, root, "change_budget", %{"delta_nano" => 1})

    assert {:ok, %{wanted: %{"reason" => "held_gave_up"}, session: %{"status" => "gave_up"}}} =
             Run.report_session(runner, root, %{
               "status" => "gave_up",
               "reason" => "Stuck",
               "run" => 0
             })

    assert {:ok, %{held_kind: nil, wanted: %{"value" => "running"}}} =
             Work.act(customer, root, "retry", %{})

    attachment = %{"label" => "Result", "url" => "https://example.com/result"}

    assert {:ok, %{state: "in_review", returned_attempt: 1, returned_attachments: [^attachment]}} =
             Work.act(runner, root, "return", %{
               "result" => "Delivered",
               "attachments" => [attachment]
             })

    assert {:ok, %{state: "in_work", attempt: 2, returned_attempt: 1} = rejected} =
             Work.act(customer, root, "reject", %{"reason" => "One more pass"})

    assert %{result: "Delivered", commitment: "Ready"} = rejected

    assert [%{attempt: 1, reason: "One more pass"}] =
             Repo.all(from rejection in Rejection, where: rejection.item_id == ^root)

    assert {:ok, _} = Work.act(runner, root, "return", %{"result" => "Delivered again"})
    assert {:ok, %{state: "accepted"}} = Work.act(customer, root, "accept", %{})
    assert {:ok, %{state: "in_handoff"}} = Work.get_item(customer, child.id)

    assert {:ok, %{state: "accepted", cancelled_children_count: 0}} =
             Work.get_item(customer, root)
  end

  test "an Owner can retry a held child" do
    owner = Accounts.scope_for_user(Matara.AcceptanceFixtures.person(:owner))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Retry held child"})
    revision = floor.default_revision_id
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, revision, %{})
    station(owner, revision, group.id, "lead")
    build = station(owner, revision, group.id, "build")

    attrs = %{"title" => "Build", "request" => "Build", "budget_nano" => 100}
    {:ok, %{root_item_id: root}} = Work.submit_order(owner, Map.put(attrs, "floor_id", floor.id))
    {:ok, %{token: runtime_token}} = Accounts.issue_runtime_token(owner.user.email)
    {:ok, runtime} = authenticate_token(runtime_token)
    {:ok, %{token: parent_token}} = Matara.Work.RunnerTokens.mint(runtime, root, %{"run" => 1})
    {:ok, parent} = authenticate_token(parent_token)

    {:ok, child} =
      Work.create_child(parent, root, Map.put(attrs, "supplying_station_id", build.id))

    assert {:ok, %{held_kind: "crashes"}} =
             Run.report_actual(runtime, child.id, %{"value" => "crashed", "crashes" => 3})

    assert {:ok, %{held_kind: nil, wanted: %{"value" => "running"}}} =
             Work.act(owner, child.id, "retry", %{})
  end

  defp station(owner, revision_id, group_id, name) do
    assert {:ok, station} =
             Revisions.create_station(owner, revision_id, %{
               "group_id" => group_id,
               "name" => name
             })

    station
  end
end
