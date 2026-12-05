defmodule Matara.AskTest do
  use Matara.DataCase, async: true

  alias Matara.{AcceptanceFixtures, Accounts, CrossContext, History, Revisions, Work}

  test "submitter and other Owners can answer customer Asks while Stations answer their own" do
    submitter = Accounts.scope_for_user(AcceptanceFixtures.person(:member))
    owner = Accounts.scope_for_user(AcceptanceFixtures.person(:owner))
    other_member = Accounts.scope_for_user(AcceptanceFixtures.person(:member))
    submitter_id = submitter.subject_id
    owner_id = owner.subject_id

    assert {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Customer Asks"})
    revision = floor.default_revision_id
    assert {:ok, %{data: [group]}} = Revisions.list_groups(owner, revision, %{})
    assert {:ok, lead} = station(owner, revision, group.id, "lead")
    assert {:ok, build} = station(owner, revision, group.id, "build")
    lead_id = lead.id
    attrs = %{"title" => "Delivery", "request" => "Prepare the delivery", "budget_nano" => 100}

    assert {:ok, %{id: order, root_item_id: root}} =
             Work.submit_order(submitter, Map.put(attrs, "floor_id", floor.id))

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

    build_runner = runner(runtime, child)

    assert {:ok, %{id: customer_ask}} =
             Work.ask(lead_runner, root, %{"text" => "Which release?"})

    assert {:ok, %{id: internal_ask}} =
             Work.ask(build_runner, child, %{"text" => "Which branch?", "wait" => true})

    open_for_me = %{"state" => "open", "addressed_to" => "me"}
    reply = %{"answer" => "Use the latest."}

    for person <- [submitter, owner] do
      assert {:ok, %{data: [%{id: ^customer_ask}]}} =
               Work.list_asks(person, order, open_for_me)

      assert {:error, :forbidden} = Work.answer_ask(person, internal_ask, reply)
    end

    assert {:ok, %{data: []}} = Work.list_asks(other_member, order, open_for_me)
    assert {:ok, %{data: [_, _]}} = Work.list_asks(other_member, order, %{})
    assert {:error, :forbidden} = Work.answer_ask(other_member, customer_ask, reply)

    assert {:ok, %{data: [%{id: ^internal_ask}]}} =
             Work.list_asks(lead_runner, order, open_for_me)

    assert {:error, {:rule, _}} = Work.answer_ask(build_runner, internal_ask, reply)
    assert {:error, {:rule, _}} = Work.answer_ask(lead_runner, customer_ask, reply)

    assert {:ok,
            %{
              asked_to: %{kind: "user", id: ^submitter_id},
              answered_by: %{kind: "user", id: ^owner_id}
            }} = Work.answer_ask(owner, customer_ask, reply)

    assert {:ok, %{data: [%{id: ^customer_ask, answered_by: %{id: ^owner_id}}]}} =
             Work.list_asks(owner, order, %{"state" => "answered", "addressed_to" => "me"})

    assert {:ok,
            %{
              data: [
                %{
                  actor: %{"kind" => "person", "id" => ^owner_id},
                  detail: %{"ask_id" => ^customer_ask}
                }
              ]
            }} = History.list_events(submitter, order, %{"kind" => "ask_answered"})

    assert {:ok, %{id: another_ask}} =
             Work.ask(lead_runner, root, %{"text" => "When should it ship?"})

    assert {:ok, %{answered_by: %{kind: "user", id: ^submitter_id}}} =
             Work.answer_ask(submitter, another_ask, reply)

    assert {:ok, %{answered_by: %{kind: "station", id: ^lead_id}}} =
             Work.answer_ask(lead_runner, internal_ask, reply)
  end

  defp station(owner, revision, group, name) do
    Revisions.create_station(owner, revision, %{"group_id" => group, "name" => name})
  end

  defp runner(runtime, item) do
    assert {:ok, %{token: token}} = CrossContext.mint_runner_token(runtime, item, %{"run" => 1})
    assert {:ok, scope} = CrossContext.authenticate_token(token)
    scope
  end
end
