defmodule Matara.QuestionTest do
  use Matara.DataCase, async: true

  alias Matara.{AcceptanceFixtures, Accounts, Floors, History, Work}
  alias Matara.Accounts.Scope

  test "submitter and other Owners can answer customer Questions while Stations answer their own" do
    submitter = Scope.for_user(AcceptanceFixtures.person(:member))
    owner = Scope.for_user(AcceptanceFixtures.person(:owner))
    other_member = Scope.for_user(AcceptanceFixtures.person(:member))
    submitter_id = submitter.subject_id
    owner_id = owner.subject_id

    assert {:ok, floor} = Floors.create_floor(owner, %{"name" => "Customer Questions"})
    revision = floor.default_revision_id
    assert {:ok, %{data: [group]}} = Floors.list_groups(owner, revision, %{})
    assert {:ok, lead} = station(owner, revision, group.id, "lead")
    assert {:ok, build} = station(owner, revision, group.id, "build")
    lead_id = lead.id
    attrs = %{"title" => "Delivery", "request" => "Prepare the delivery", "budget_nano" => 100}

    assert {:ok, %{id: order, root_item_id: root}} =
             Work.submit_order(submitter, Map.put(attrs, "floor_id", floor.id))

    assert {:ok, %{token: token}} = Accounts.issue_runtime_token(owner.user.email)
    assert {:ok, runtime} = Accounts.authenticate_token(token)
    lead_runner = runner(runtime, root)

    assert {:ok, _} = Work.act(lead_runner, root, "commit", %{"understanding" => "Ready"})

    assert {:ok, %{id: child}} =
             Work.create_child(
               lead_runner,
               root,
               Map.put(attrs, "supplying_station_id", build.id)
             )

    build_runner = runner(runtime, child)

    assert {:ok, %{id: customer_question}} =
             Work.ask_question(lead_runner, root, %{"text" => "Which release?"})

    assert {:ok, %{id: internal_question}} =
             Work.ask_question(build_runner, child, %{"text" => "Which branch?", "wait" => true})

    open_for_me = %{"state" => "open", "addressed_to" => "me"}
    reply = %{"answer" => "Use the latest."}

    for person <- [submitter, owner] do
      assert {:ok, %{data: [%{id: ^customer_question}]}} =
               Work.list_questions(person, order, open_for_me)

      assert {:error, :forbidden} = Work.answer_question(person, internal_question, reply)
    end

    assert {:ok, %{data: []}} = Work.list_questions(other_member, order, open_for_me)
    assert {:ok, %{data: [_, _]}} = Work.list_questions(other_member, order, %{})
    assert {:error, :forbidden} = Work.answer_question(other_member, customer_question, reply)

    assert {:ok, %{data: [%{id: ^internal_question}]}} =
             Work.list_questions(lead_runner, order, open_for_me)

    assert {:error, {:rule, _}} = Work.answer_question(build_runner, internal_question, reply)
    assert {:error, {:rule, _}} = Work.answer_question(lead_runner, customer_question, reply)

    assert {:ok,
            %{
              asked_to: %{kind: "user", id: ^submitter_id},
              answered_by: %{kind: "user", id: ^owner_id}
            }} = Work.answer_question(owner, customer_question, reply)

    assert {:ok, %{data: [%{id: ^customer_question, answered_by: %{id: ^owner_id}}]}} =
             Work.list_questions(owner, order, %{"state" => "answered", "addressed_to" => "me"})

    assert {:ok,
            %{
              data: [
                %{
                  actor: %{"kind" => "person", "id" => ^owner_id},
                  detail: %{"question_id" => ^customer_question}
                }
              ]
            }} = History.list_events(submitter, order, %{"kind" => "question_answered"})

    assert {:ok, %{id: another_question}} =
             Work.ask_question(lead_runner, root, %{"text" => "When should it ship?"})

    assert {:ok, %{answered_by: %{kind: "user", id: ^submitter_id}}} =
             Work.answer_question(submitter, another_question, reply)

    assert {:ok, %{answered_by: %{kind: "station", id: ^lead_id}}} =
             Work.answer_question(lead_runner, internal_question, reply)
  end

  defp station(owner, revision, group, name) do
    Floors.create_station(owner, revision, %{"group_id" => group, "name" => name})
  end

  defp runner(runtime, item) do
    assert {:ok, %{token: token}} = Accounts.mint_runner_token(runtime, item, %{"run" => 1})
    assert {:ok, scope} = Accounts.authenticate_token(token)
    scope
  end
end
