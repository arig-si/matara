defmodule MataraWeb.Mcp.CustomerToolsTest do
  use Matara.DataCase, async: true

  alias Matara.{AcceptanceFixtures, Accounts, Floors, History, Work}
  alias Matara.Accounts.Scope
  alias MataraWeb.Mcp.CustomerTools

  @catalog [
    {"list_floors", [], ~w(limit after), ~w(create_work_order.floor_id next_after)},
    {"create_work_order", ~w(floor_id title request budget_nano),
     ~w(revision_id profile acceptance due_on customer_id customer_email attachments),
     ["work_order_id", "submitter", "designated customer"]},
    {"get_work_order", ~w(work_order_id), ~w(limit questions_after approvals_after trouble_after),
     ["work_order_id", "root.result"]},
    {"wait_on_work_order", ~w(work_order_id), ~w(timeout_seconds on),
     ["taskId", "tasks/get", "tasks/cancel"]},
    {"answer", ~w(question_id answer), [], ["question_id", "ApprovalRequests"]},
    {"amend_work_order", ~w(work_order_id reply), ~w(title request acceptance), ["handoff"]},
    {"add_budget", ~w(work_order_id delta_nano), [], ["nanodollars", "spent_nano"]},
    {"accept_work_order", ~w(work_order_id), [], ["in_review", "root.result"]},
    {"reject_work_order", ~w(work_order_id reason), [], ["in_review", "reason"]},
    {"cancel_work_order", ~w(work_order_id), ~w(reason), ["descendants", "tasks/cancel"]}
  ]

  test "discovery exposes the ten tools in catalog order with a guide and closed input schema" do
    definitions = CustomerTools |> apply(:definitions, []) |> json_keys()
    assert Enum.map(definitions, &Map.fetch!(&1, "name")) == Enum.map(@catalog, &elem(&1, 0))

    for {definition, {name, required, optional, guide_phrases}} <- Enum.zip(definitions, @catalog) do
      assert %{
               "description" => guide,
               "inputSchema" =>
                 %{
                   "type" => "object",
                   "additionalProperties" => false,
                   "properties" => properties
                 } = schema
             } = definition

      for phrase <- guide_phrases do
        assert guide =~ phrase, "#{name} guide must mention #{phrase}"
      end

      assert Enum.sort(Map.get(schema, "required", [])) == Enum.sort(required)

      assert Enum.sort(Map.keys(properties)) == Enum.sort(required ++ optional)

      for {field, property} <- properties do
        assert %{"description" => description} = property
        assert String.trim(description) != "", "#{name}.#{field} needs an input description"
      end
    end
  end

  test "a Viewer lists Floors by UUID using an exclusive cursor and a null last cursor" do
    owner = person(:owner)
    viewer = person(:viewer)
    floors = Enum.map(["West", "East"], &floor(owner, &1))
    [first, last] = Enum.sort_by(floors, & &1.id)

    for {args, expected_floor, cursor} <- [
          {%{"limit" => 1}, first, first.id},
          {%{"limit" => 1, "after" => first.id}, last, nil}
        ] do
      assert call(viewer, "list_floors", args) ==
               {:ok,
                %{
                  "data" => [
                    %{
                      "id" => expected_floor.id,
                      "name" => expected_floor.name,
                      "top_group_name" => expected_floor.top_group_name,
                      "default_revision_id" => expected_floor.default_revision_id,
                      "default_revision_number" => 1
                    }
                  ],
                  "next_after" => cursor
                }}
    end

    assert {:ok, %{"data" => [], "next_after" => nil}} =
             call(viewer, "list_floors", %{"after" => last.id})
  end

  test "ordinary calls reject arguments outside their advertised schemas" do
    member = person(:member)

    for args <- [%{"limit" => 101}, %{"unexpected" => true}] do
      assert {:error, _reason} = call(member, "list_floors", args)
    end

    attrs = order_attrs(floor(person(:owner), "Validation"))

    for budget <- [0, 9_223_372_036_854_775_808] do
      assert {:error, %Ecto.Changeset{errors: errors}} =
               call(member, "create_work_order", Map.put(attrs, "budget_nano", budget))

      assert Keyword.has_key?(errors, :budget_nano)
    end
  end

  describe "customer commands" do
    setup do
      owner = person(:owner)
      member = person(:member)
      viewer = person(:viewer)
      floor = floor(owner, "Deliveries")
      revision = floor.default_revision_id
      assert {:ok, %{data: [group]}} = Floors.list_groups(owner, revision, %{})

      assert {:ok, _lead} =
               Floors.create_station(owner, revision, %{"group_id" => group.id, "name" => "lead"})

      assert {:ok, helper} =
               Floors.create_station(owner, revision, %{
                 "group_id" => group.id,
                 "name" => "helper"
               })

      %{owner: owner, member: member, viewer: viewer, floor: floor, helper: helper}
    end

    test "discovery and create use the Work Order title limit in grapheme clusters",
         %{member: member, floor: floor} do
      definitions = CustomerTools |> apply(:definitions, []) |> json_keys()
      create = Enum.find(definitions, &(&1["name"] == "create_work_order"))
      title_schema = get_in(create, ["inputSchema", "properties", "title"])

      assert title_schema["description"] =~ "1000 grapheme clusters"
      refute Map.has_key?(title_schema, "maxLength")

      title = String.duplicate("e\u0301", 1_000)
      attrs = Map.put(order_attrs(floor), "title", title)

      assert {:ok, %{"title" => ^title}} = call(member, "create_work_order", attrs)

      assert {:error, %Ecto.Changeset{errors: errors}} =
               call(member, "create_work_order", Map.put(attrs, "title", title <> "x"))

      assert Keyword.has_key?(errors, :title)
    end

    test "create saves a delegated order on the default Revision with exact nano and request text",
         %{member: submitter, viewer: customer, floor: floor} do
      attrs =
        floor
        |> order_attrs()
        |> Map.merge(%{
          "customer_id" => customer.subject_id,
          "budget_nano" => 9_007_199_254_740_993,
          "due_on" => "2027-01-02",
          "attachments" => [%{"label" => "Scope", "url" => "https://example.com/scope"}]
        })

      assert {:ok, %{"work_order_id" => order_id, "root_item_id" => root_id} = payload} =
               call(submitter, "create_work_order", attrs)

      assert {:ok, order} = Work.get_order(customer, order_id)

      assert payload ==
               order
               |> json_keys()
               |> Map.take(~w(id revision_id floor_id root_item_id title created_at submitted_by
                              customer_id due_on state held_kind budget_nano spent_nano))
               |> Map.put("work_order_id", order_id)

      assert %{
               "id" => order_id,
               "title" => attrs["title"],
               "floor_id" => floor.id,
               "revision_id" => floor.default_revision_id,
               "submitted_by" => %{"kind" => "person", "id" => submitter.subject_id},
               "customer_id" => customer.subject_id,
               "due_on" => "2027-01-02",
               "state" => "in_handoff",
               "held_kind" => nil,
               "budget_nano" => 9_007_199_254_740_993,
               "spent_nano" => 0
             } == Map.drop(payload, ~w(root_item_id created_at work_order_id))

      assert {:ok, root} = Work.get_item(customer, root_id)
      assert root.request == attrs["request"]
      assert root.attachments == attrs["attachments"]
      assert root.order_id == order_id
    end

    test "delegation by email follows Person visibility and Viewers cannot submit",
         %{member: member, viewer: viewer, floor: floor} do
      admin = person(:admin)
      attrs = order_attrs(floor)
      delegated = Map.put(attrs, "customer_email", viewer.user.email)
      customer_id = viewer.subject_id
      member_id = member.subject_id

      assert_forbidden(viewer, "create_work_order", attrs, :post, "/orders", attrs)

      assert {:error, %Ecto.Changeset{errors: errors}} =
               call(member, "create_work_order", delegated)

      assert Keyword.has_key?(errors, :customer_email)

      token = AcceptanceFixtures.person_token(member.user).token

      assert %{status: 422} =
               AcceptanceFixtures.request(token, :post, "/orders", delegated)

      assert {:ok, %{"customer_id" => ^member_id}} =
               call(
                 member,
                 "create_work_order",
                 Map.put(attrs, "customer_email", member.user.email)
               )

      assert {:ok, %{"work_order_id" => id, "customer_id" => ^customer_id}} =
               call(admin, "create_work_order", delegated)

      assert {:ok, %{customer_id: ^customer_id}} = Work.get_order(member, id)
    end

    test "a delegated root Question goes to the submitter and accepts their full answer",
         %{owner: owner, member: submitter, viewer: customer, floor: floor} do
      order = submit(submitter, floor, %{"customer_id" => customer.subject_id})
      runner = runner(owner, order.root_item_id)
      commit(runner, order.root_item_id)
      question = ask(runner, order.root_item_id)

      args = %{
        "question_id" => question.id,
        "answer" => "  Use the signed release.\nSecond line."
      }

      for person <- [customer, person(:member), person(:admin)] do
        assert_forbidden(person, "answer", args, :put, "/questions/#{question.id}/answer", %{
          "answer" => args["answer"]
        })
      end

      assert_answer(submitter, order, question, args)

      assert {:error, {:rule, message}} =
               call(submitter, "answer", Map.put(args, "answer", "Replacement answer"))

      assert message =~ "answered"
    end

    test "a Viewer recipient and an unrelated Owner can answer user-addressed Questions",
         %{owner: owner, member: recipient, floor: floor} do
      order = submit(recipient, floor)
      runner = runner(owner, order.root_item_id)
      commit(runner, order.root_item_id)
      question = ask(runner, order.root_item_id)
      second = ask(runner, order.root_item_id)

      # Store the new role after the Member has submitted the order.
      viewer = recipient.user |> change(role: :viewer) |> Repo.update!() |> Scope.for_user()

      assert_answer(viewer, order, question, %{
        "question_id" => question.id,
        "answer" => "Reply from the Viewer."
      })

      assert_answer(owner, order, second, %{
        "question_id" => second.id,
        "answer" => "Reply from the Owner."
      })
    end

    test "even an Owner cannot answer an open Station-addressed Question",
         %{owner: owner, member: member, floor: floor, helper: station} do
      order = submit(member, floor)
      lead = runner(owner, order.root_item_id)
      commit(lead, order.root_item_id)
      child = child(lead, order.root_item_id, station)
      helper = runner(owner, child.id)
      commit(helper, child.id)
      question = ask(helper, child.id)

      assert question.asked_to.kind == "station"

      assert_forbidden(
        owner,
        "answer",
        %{"question_id" => question.id, "answer" => "Branch A"},
        :put,
        "/questions/#{question.id}/answer",
        %{"answer" => "Branch A"}
      )

      assert {:ok, %{data: [%{state: "open", answer: nil}]}} =
               Work.list_questions(owner, order.id, %{})
    end

    test "a cross-person Member amends, resumes budget, rejects and accepts the persisted root",
         %{owner: owner, member: submitter, viewer: viewer, floor: floor} do
      member = person(:member)
      order = submit(submitter, floor, %{"customer_id" => viewer.subject_id})
      root = order.root_item_id
      runner = runner(owner, root)

      assert {:ok, %{state: "pushed_back"}} =
               Work.act(runner, root, "push_back", %{"reasons" => "Clarify the request."})

      amend = %{"reply" => "Here is the scope.", "request" => "  Revised request.\n"}
      assert_viewer_denied(viewer, order, "amend_work_order", "amend", amend)
      assert_receipt(member, order, "amend_work_order", amend, "in_handoff", 1, 100, 0)
      assert {:ok, updated} = Work.get_item(submitter, root)
      assert updated.request == amend["request"]
      assert_history(member, order, "amended", "reply", amend["reply"])

      commit(runner, root)

      assert {:ok, %{state: "paused", spent_nano: 100}} =
               Work.report_spend(runner, root, %{"amount_nano" => 100, "model" => "test-model"})

      delta = %{"delta_nano" => 10}
      assert_viewer_denied(viewer, order, "add_budget", "change_budget", delta)
      assert_receipt(member, order, "add_budget", delta, "in_work", 1, 110, 100)

      negative = %{"delta_nano" => -1}
      assert_receipt(member, order, "add_budget", negative, "in_work", 1, 109, 100)

      return_for_review(runner, root)
      reject = %{"reason" => "Revise the first section."}
      assert_viewer_denied(viewer, order, "reject_work_order", "reject", reject)
      assert_receipt(member, order, "reject_work_order", reject, "in_work", 2, 109, 100)
      assert_history(member, order, "rejected", "reason", reject["reason"])

      return_for_review(runner, root)
      assert_viewer_denied(viewer, order, "accept_work_order", "accept", %{})
      assert_receipt(member, order, "accept_work_order", %{}, "accepted", 2, 109, 100)

      assert {:error, {:rule, message}} =
               call(member, "accept_work_order", %{"work_order_id" => order.id})

      assert message =~ "accepted"
    end

    test "cancel uses the order ID and cancels open descendants",
         %{owner: owner, member: submitter, viewer: viewer, floor: floor, helper: station} do
      order = submit(submitter, floor)
      root = order.root_item_id
      lead = runner(owner, root)
      commit(lead, root)
      child = child(lead, root, station)
      member = person(:member)

      for invalid_id <- [root, child.id] do
        assert {:error, :not_found} =
                 call(member, "cancel_work_order", %{"work_order_id" => invalid_id})
      end

      assert {:ok, %{state: "in_work"}} = Work.get_item(member, root)
      assert {:ok, %{state: "in_handoff"}} = Work.get_item(member, child.id)

      args = %{"reason" => "Delivery is no longer needed."}
      assert_viewer_denied(viewer, order, "cancel_work_order", "cancel", args)
      assert_receipt(member, order, "cancel_work_order", args, "cancelled", 1, 100, 0)
      assert {:ok, %{state: "cancelled"}} = Work.get_item(submitter, child.id)
      assert_history(member, order, "cancelled", "reason", args["reason"])
    end
  end

  defp floor(owner, name) do
    assert {:ok, floor} = Floors.create_floor(owner, %{"name" => name})
    floor
  end

  defp person(role), do: role |> AcceptanceFixtures.person() |> Scope.for_user()

  defp order_attrs(floor) do
    %{
      "floor_id" => floor.id,
      "title" => "Delivery",
      "request" => "  Prepare the delivery.\nInclude the notes.",
      "budget_nano" => 100
    }
  end

  defp submit(person, floor, extra \\ %{}) do
    assert {:ok, order} = Work.submit_order(person, Map.merge(order_attrs(floor), extra))
    order
  end

  defp runner(owner, item_id) do
    assert {:ok, runtime} =
             owner.user |> AcceptanceFixtures.runtime_fixture() |> Accounts.authenticate_token()

    assert {:ok, %{token: token}} = Accounts.mint_runner_token(runtime, item_id, %{"run" => 1})
    assert {:ok, runner} = Accounts.authenticate_token(token)
    runner
  end

  defp child(lead, root, station) do
    assert {:ok, child} =
             Work.create_child(lead, root, %{
               "supplying_station_id" => station.id,
               "title" => "Check the notes",
               "request" => "Verify the release notes.",
               "budget_nano" => 20
             })

    child
  end

  defp commit(runner, root) do
    assert {:ok, %{state: "in_work"}} =
             Work.act(runner, root, "commit", %{"understanding" => "Ready"})
  end

  defp return_for_review(runner, root) do
    assert {:ok, %{state: "in_review"}} =
             Work.act(runner, root, "return", %{"result" => "Ready for review."})
  end

  defp ask(runner, item_id) do
    assert {:ok, %{state: "open"} = question} =
             Work.ask_question(runner, item_id, %{"text" => "Which release?", "wait" => false})

    question
  end

  defp assert_answer(person, order, question, args) do
    id = question.id
    submitter = order.submitted_by.id
    answerer = person.subject_id
    answer = args["answer"]

    assert {:ok,
            %{
              "id" => ^id,
              "question_id" => ^id,
              "state" => "answered",
              "asked_to" => %{"kind" => "user", "id" => ^submitter},
              "answered_by" => %{"kind" => "user", "id" => ^answerer},
              "answer" => ^answer,
              "answered_at" => answered_at
            } = payload} = call(person, "answer", args)

    assert {:ok, _, 0} = DateTime.from_iso8601(answered_at)

    assert {:ok, %{data: answered}} =
             Work.list_questions(person, order.id, %{"state" => "answered"})

    assert %{item_id: root} = persisted = Enum.find(answered, &(&1.id == id))
    assert root == order.root_item_id
    assert payload == Map.put(json_keys(persisted), "question_id", id)
  end

  defp assert_viewer_denied(viewer, order, tool, action, attrs) do
    assert_forbidden(
      viewer,
      tool,
      Map.put(attrs, "work_order_id", order.id),
      :post,
      "/items/#{order.root_item_id}/actions/#{action}",
      attrs
    )
  end

  defp assert_forbidden(person, tool, args, method, path, body) do
    token = AcceptanceFixtures.person_token(person.user).token
    assert %{status: 403} = AcceptanceFixtures.request(token, method, path, body)
    assert {:error, :forbidden} = call(person, tool, args)
  end

  defp assert_receipt(person, order, tool, attrs, state, attempt, budget, spent) do
    assert {:ok, receipt} = call(person, tool, Map.put(attrs, "work_order_id", order.id))

    assert receipt === %{
             "work_order_id" => order.id,
             "root_item_id" => order.root_item_id,
             "state" => state,
             "attempt" => attempt,
             "budget_nano" => budget,
             "spent_nano" => spent
           }

    assert {:ok, %{state: ^state, attempt: ^attempt, budget_nano: ^budget, spent_nano: ^spent}} =
             Work.get_item(person, order.root_item_id)
  end

  defp assert_history(person, order, kind, key, value) do
    assert {:ok, %{data: events}} = History.list_events(person, order.id, %{"kind" => kind})
    root_id = order.root_item_id
    assert %{detail: %{^key => ^value}} = Enum.find(events, &(&1.work_item_id == root_id))
  end

  # Dynamic calls let the skipped file compile on main before the module exists.
  defp call(scope, name, args) do
    case apply(CustomerTools, :call, [scope, name, args]) do
      {:ok, payload} -> {:ok, json_keys(payload)}
      {:error, _} = error -> error
    end
  end

  defp json_keys(value), do: value |> JSON.encode!() |> JSON.decode!()
end
