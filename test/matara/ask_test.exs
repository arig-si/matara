defmodule Matara.AskTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Revisions
  alias Matara.Runtime
  alias Matara.Work
  alias Matara.WorkProjections

  test "submitter and other Owners can answer customer Asks while Stations answer their own" do
    projections = WorkProjections.start()
    submitter = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    other_member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    submitter_id = submitter.subject_id
    owner_id = owner.subject_id

    assert {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Customer Asks"})
    revision = floor.default_revision_id
    assert {:ok, %{data: [group]}} = Revisions.list_groups(owner, revision, %{})
    assert {:ok, lead} = station(owner, revision, group.id, "lead")
    assert {:ok, build} = station(owner, revision, group.id, "build")
    lead_id = lead.id
    attrs = %{"title" => "Delivery", "request" => "Prepare the delivery", "budget_nano" => 100}

    assert {:ok, %{id: order, root_work_item_id: root}} =
             Work.submit_work_order(submitter, Map.put(attrs, "floor_id", floor.id))

    order = to_string(order)
    root = to_string(root)

    assert {:ok, %{token: token}} = Accounts.issue_runtime_token(owner.user.email)
    assert {:ok, runtime} = CrossContext.authenticate_token(token)
    lead_runner = runner(runtime, root)

    assert {:ok, _} = Work.act(lead_runner, root, "commit", %{"understanding" => "Ready"})

    assert {:ok, %{id: child}} =
             Work.create_child(
               lead_runner,
               root,
               Map.put(attrs, "supplying_station_id", build.id)
             )

    child = to_string(child)
    build_runner = runner(runtime, child)

    assert {:ok, %{id: customer_ask}} =
             Work.post_ask(lead_runner, root, %{"text" => "Which release?"})

    assert {:ok, %{id: internal_ask}} =
             Work.post_ask(build_runner, child, %{"text" => "Which branch?", "wait" => true})

    open_for_me = %{"state" => "open", "addressed_to" => "me"}
    reply = %{"answer" => "Use the latest."}

    for user <- [submitter, owner] do
      assert {:ok, %{data: [%{id: ^customer_ask}]}} =
               Work.list_asks(user, order, open_for_me)

      assert {:error, {:forbidden, _}} = Work.answer_ask(user, internal_ask, reply)
    end

    assert {:ok, %{data: []}} = Work.list_asks(other_member, order, open_for_me)
    assert {:ok, %{data: [_, _]}} = Work.list_asks(other_member, order, %{})
    assert {:error, {:forbidden, _}} = Work.answer_ask(other_member, customer_ask, reply)

    assert {:ok, %{data: [%{id: ^internal_ask}]}} =
             Work.list_asks(lead_runner, order, open_for_me)

    assert {:error, {:forbidden, _}} = Work.answer_ask(build_runner, internal_ask, reply)
    assert {:error, {:forbidden, _}} = Work.answer_ask(lead_runner, customer_ask, reply)

    assert {:ok,
            %{
              asked_to_kind: :user,
              asked_to_id: ^submitter_id,
              state: :answered,
              answered_by_user_id: ^owner_id
            }} = Work.post_answer(owner, customer_ask, reply)

    assert {:ok, %{data: [%{id: ^customer_ask, answered_by_user_id: ^owner_id}]}} =
             Work.list_asks(owner, order, %{"state" => "answered", "addressed_to" => "me"})

    WorkProjections.settle(projections)
    customer_ask_id = to_string(customer_ask)

    assert {:ok,
            %{
              data: [
                %{
                  actor: %{"kind" => "user", "id" => ^owner_id},
                  detail: %{"ask_id" => ^customer_ask_id}
                }
              ]
            }} = CrossContext.list_history(submitter, order, %{"kind" => "ask_answered"})

    assert {:ok, %{id: another_ask}} =
             Work.post_ask(lead_runner, root, %{"text" => "When should it ship?"})

    assert {:ok, %{state: :answered, answered_by_user_id: ^submitter_id}} =
             Work.post_answer(submitter, another_ask, reply)

    assert {:ok,
            %{
              state: :answered,
              asked_to_kind: :station,
              asked_to_id: ^lead_id,
              answered_by_user_id: nil
            }} = Work.post_answer(lead_runner, internal_ask, reply)
  end

  defp station(owner, revision, group, name) do
    ByID.create_station(owner, revision, %{"group_id" => group, "name" => name})
  end

  defp runner(runtime, item) do
    assert {:ok, %{token: token}} = Runtime.mint_runner_token(runtime, item, %{"run" => 1})
    assert {:ok, scope} = CrossContext.authenticate_token(token)
    scope
  end
end
