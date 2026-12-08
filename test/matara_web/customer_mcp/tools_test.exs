defmodule MataraWeb.CustomerMcp.ToolsTest do
  use Matara.DataCase, async: true

  alias Matara.{AcceptanceFixtures, Accounts, CrossContext, Revisions, WorkProjections}
  alias Matara.Work.{Evented, Ids}
  alias Matara.Files.File
  alias Matara.Floors.FloorFile
  alias MataraWeb.CustomerMcp.Tools
  alias MataraWeb.WorkJson

  @catalog [
    {"list_floors", [], ~w(limit after), ~w(create_work_order.floor_id next_after)},
    {"create_work_order", ~w(floor_id title request budget_nano),
     ~w(revision_id profile acceptance due_on customer_id customer_email attachments),
     ["work_order_id", "submitter", "designated customer"]},
    {"get_work_order", ~w(work_order_id), ~w(limit asks_after approvals_after trouble_after),
     ["work_order_id", "root.result"]},
    {"answer", ~w(ask_id answer), [], ["ask_id", "question or direction", "ApprovalRequests"]},
    {"amend_work_order", ~w(work_order_id reply), ~w(title request acceptance), ["handoff"]},
    {"add_budget", ~w(work_order_id delta_nano), [], ["nanodollars", "spent_nano"]},
    {"accept_work_order", ~w(work_order_id), [], ["in_review", "root.result"]},
    {"reject_work_order", ~w(work_order_id reason), [], ["in_review", "reason"]},
    {"cancel_work_order", ~w(work_order_id), ~w(reason), ["descendants"]}
  ]

  test "discovery exposes the nine tools in catalog order with a guide and closed input schema" do
    definitions = Tools.definitions() |> json_keys()
    assert Enum.map(definitions, &Map.fetch!(&1, "name")) == Enum.map(@catalog, &elem(&1, 0))

    for {definition, {name, required, optional, guide_phrases}} <- Enum.zip(definitions, @catalog) do
      assert %{
               "description" => guide,
               "execution" => %{"taskSupport" => "forbidden"},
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

  test "invalid inputs return field errors before looking up Floors, Work Orders or Asks" do
    member = person(:member)
    id = Ecto.UUID.generate()
    order_id = to_string(Ids.new_work_order_id())
    ask_id = to_string(Ids.new_ask_id())
    attrs = order_attrs(%{id: id})

    cases = [
      {"list_floors", nil, :arguments},
      {"list_floors", %{"unexpected" => true}, :arguments},
      {"list_floors", %{"limit" => nil}, :limit},
      {"list_floors", %{"limit" => 101}, :limit},
      {"list_floors", %{"limit" => 1.0}, :limit},
      {"list_floors", %{"after" => "bad"}, :after},
      {"get_work_order", %{"work_order_id" => nil}, :work_order_id},
      {"get_work_order", %{"work_order_id" => order_id, "trouble_after" => false},
       :trouble_after},
      {"get_work_order", %{"work_order_id" => order_id, "asks_after" => "bad"}, :asks_after},
      {"get_work_order", %{"work_order_id" => order_id, "questions_after" => ask_id}, :arguments},
      {"answer", %{"question_id" => ask_id, "answer" => "Reply"}, :arguments},
      {"answer", %{"ask_id" => ask_id, "answer" => ""}, :answer},
      {"answer", %{"ask_id" => ask_id, "answer" => String.duplicate("x", 20_001)}, :answer},
      {"amend_work_order", %{"work_order_id" => order_id, "reply" => " \n"}, :reply},
      {"reject_work_order", %{"work_order_id" => order_id, "reason" => " \n"}, :reason},
      {"cancel_work_order", %{"work_order_id" => order_id, "reason" => "bad\0reason"}, :reason},
      {"accept_work_order", %{"work_order_id" => "not a UUID"}, :work_order_id}
    ]

    for {tool, args, field} <- cases, do: assert_invalid(member, tool, args, field)

    for {key, value} <- [
          {"title", 5},
          {"request", nil},
          {"acceptance", false},
          {"due_on", "2027-02-29"},
          {"due_on", "0000-01-01"},
          {"due_on", "2027-1-01"},
          {"profile", "Invalid Profile"},
          {"profile", String.duplicate("p", 65)},
          {"customer_email", ""},
          {"budget_nano", 0},
          {"budget_nano", 10.5},
          {"budget_nano", 1.0e2},
          {"budget_nano", "100"},
          {"budget_nano", 9_223_372_036_854_775_808},
          {"attachments", List.duplicate(%{"label" => "x", "url" => "https://example.com"}, 101)}
        ] do
      assert_invalid(
        member,
        "create_work_order",
        Map.put(attrs, key, value),
        String.to_existing_atom(key)
      )
    end

    both_customers =
      Map.merge(attrs, %{"customer_id" => id, "customer_email" => member.user.email})

    assert_invalid(member, "create_work_order", both_customers, :customer_email)

    for {attachment, path} <- [
          {%{"label" => "Bad URL", "url" => "file:///tmp/foo"}, "attachments[0].url"},
          {%{"label" => "Bad SHA", "file_sha256" => "bad"}, "attachments[0].file_sha256"},
          {%{"label" => "Extra", "url" => "https://example.com", "extra" => true},
           "attachments[0]"},
          {%{"label" => "Both", "url" => "https://example.com", "file_sha256" => "bad"},
           "attachments[0]"}
        ] do
      assert [{_, opts}] =
               assert_invalid(
                 member,
                 "create_work_order",
                 Map.put(attrs, "attachments", [attachment]),
                 :attachments
               )

      assert opts[:path] == path
    end

    for delta <- [0, 1.0, "-1", nil, -9_223_372_036_854_775_809, 9_223_372_036_854_775_808] do
      assert_invalid(
        member,
        "add_budget",
        %{"work_order_id" => order_id, "delta_nano" => delta},
        :delta_nano
      )
    end

    for delta <- [-9_223_372_036_854_775_808, 9_223_372_036_854_775_807] do
      assert {:error, :not_found} =
               call(member, "add_budget", %{"work_order_id" => order_id, "delta_nano" => delta})
    end
  end

  describe "customer commands" do
    setup do
      owner = person(:owner)
      member = person(:member)
      viewer = person(:viewer)
      floor = floor(owner, "Deliveries")
      revision = floor.default_revision_id
      assert {:ok, %{data: [group]}} = Revisions.list_groups(owner, revision, %{})

      assert {:ok, _lead} =
               Revisions.create_station(owner, revision, %{
                 "group_id" => group.id,
                 "name" => "lead"
               })

      assert {:ok, helper} =
               Revisions.create_station(owner, revision, %{
                 "group_id" => group.id,
                 "name" => "helper"
               })

      %{
        owner: owner,
        member: member,
        viewer: viewer,
        floor: floor,
        helper: helper,
        projections: WorkProjections.start()
      }
    end

    test "discovery and create use the Work Order title limit in grapheme clusters",
         %{member: member, floor: floor} do
      definitions = Tools.definitions() |> json_keys()
      create = Enum.find(definitions, &(&1["name"] == "create_work_order"))
      title_schema = get_in(create, ["inputSchema", "properties", "title"])

      assert title_schema["description"] =~ "1000 grapheme clusters"
      refute Map.has_key?(title_schema, "maxLength")

      title = String.duplicate("e\u0301", 1_000)
      attrs = Map.put(order_attrs(floor), "title", title)

      assert {:ok, %{"root_item_id" => root_id}} = call(member, "create_work_order", attrs)
      assert {:ok, %{title: ^title}} = get_item(member, root_id)

      assert {:error, %Ecto.Changeset{errors: errors}} =
               call(member, "create_work_order", Map.put(attrs, "title", title <> "x"))

      assert Keyword.has_key?(errors, :title)
    end

    test "create saves a delegated order on the default Revision with exact nano and request text",
         %{member: submitter, viewer: customer, floor: floor} do
      digest = String.duplicate("a", 64)
      file = Repo.insert!(%File{sha256: digest, media_type: "text/plain", size: 7})
      Repo.insert!(%FloorFile{floor_id: floor.id, file_id: file.id, sha256: digest})

      attrs =
        floor
        |> order_attrs()
        |> Map.merge(%{
          "customer_id" => customer.subject_id,
          "budget_nano" => 9_007_199_254_740_993,
          "due_on" => "2027-01-02",
          "attachments" => [
            %{"label" => "Scope", "url" => "https://example.com/scope"},
            %{"label" => "Scope File", "file_sha256" => digest}
          ]
        })

      assert {:ok, %{"work_order_id" => order_id, "root_item_id" => root_id} = payload} =
               call(submitter, "create_work_order", attrs)

      assert {:ok, order} = get_order(customer, order_id)

      assert payload === %{
               "work_order_id" => order_id,
               "root_item_id" => root_id,
               "state" => "in_handoff",
               "attempt" => 1,
               "budget_nano" => 9_007_199_254_740_993,
               "spent_nano" => 0
             }

      assert order.revision_id == floor.default_revision_id
      assert order.submitted_by == %{kind: "person", id: submitter.subject_id}
      assert order.customer_id == customer.subject_id
      assert order.due_on == ~D[2027-01-02]

      assert {:ok, root} = get_item(customer, root_id)
      assert root.request == attrs["request"]
      assert json_keys(root.attachments) == attrs["attachments"]
      assert root.order_id == order_id
    end

    test "an explicit Revision and exact maximum budget are stored and optional nulls use defaults",
         %{owner: owner, member: member, floor: floor} do
      assert {:ok, revision} = Revisions.fork_revision(owner, floor.default_revision_id)
      refute revision.id == floor.default_revision_id

      attrs =
        Map.merge(order_attrs(floor), %{
          "revision_id" => revision.id,
          "budget_nano" => 9_223_372_036_854_775_807,
          "attachments" => nil,
          "acceptance" => nil,
          "profile" => nil,
          "due_on" => "0001-01-01",
          "customer_email" => nil,
          "customer_id" => nil
        })

      assert {:ok, %{"work_order_id" => id, "root_item_id" => root, "budget_nano" => max}} =
               call(member, "create_work_order", attrs)

      assert max === attrs["budget_nano"]

      assert {:ok, %{revision_id: revision_id, due_on: ~D[0001-01-01], customer_id: nil}} =
               get_order(member, id)

      assert revision_id == revision.id

      assert {:ok, %{attachments: [], acceptance: nil, profile: nil}} =
               get_item(member, root)

      assert {:error, {:rule, message}} =
               call(member, "create_work_order", Map.put(attrs, "profile", "unknown"))

      assert message =~ "profile must name an available Profile"

      assert [{_, opts}] =
               assert_invalid(
                 member,
                 "create_work_order",
                 Map.put(attrs, "attachments", [
                   %{"label" => "Missing File", "file_sha256" => String.duplicate("a", 64)}
                 ]),
                 :attachments
               )

      assert opts[:path] == "attachments[0].file_sha256"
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

      assert {:ok, %{"work_order_id" => own_id}} =
               call(
                 member,
                 "create_work_order",
                 Map.put(attrs, "customer_email", member.user.email)
               )

      assert {:ok, %{customer_id: ^member_id}} = get_order(member, own_id)

      assert {:ok, %{"work_order_id" => id}} =
               call(admin, "create_work_order", delegated)

      assert {:ok, %{customer_id: ^customer_id}} = get_order(member, id)
    end

    test "a delegated root Ask goes to the submitter and accepts their full answer",
         %{owner: owner, member: submitter, viewer: customer, floor: floor} do
      order = submit(submitter, floor, %{"customer_id" => customer.subject_id})
      runner = runner(owner, order.root_item_id)
      commit(runner, order.root_item_id)
      ask = ask(runner, order.root_item_id)

      args = %{
        "ask_id" => ask.id,
        "answer" => "  Use the signed release.\nSecond line."
      }

      for person <- [customer, person(:member), person(:admin)] do
        assert_forbidden(person, "answer", args, :put, "/asks/#{ask.id}/answer", %{
          "answer" => args["answer"]
        })
      end

      assert_answer(submitter, order, ask, args)

      assert {:error, {:rule, message}} =
               call(submitter, "answer", Map.put(args, "answer", "Replacement answer"))

      assert message == "Ask #{ask.id} is answered. You can only answer an open Ask."
    end

    test "a Viewer recipient and an unrelated Owner can answer user-addressed Asks",
         %{owner: owner, member: recipient, floor: floor} do
      order = submit(recipient, floor)
      runner = runner(owner, order.root_item_id)
      commit(runner, order.root_item_id)
      ask = ask(runner, order.root_item_id)
      second = ask(runner, order.root_item_id)

      # Store the new role after the Member has submitted the order.
      viewer =
        recipient.user |> change(role: :viewer) |> Repo.update!() |> Accounts.scope_for_user()

      assert_answer(viewer, order, ask, %{
        "ask_id" => ask.id,
        "answer" => "Reply from the Viewer."
      })

      assert_answer(owner, order, second, %{
        "ask_id" => second.id,
        "answer" => "Reply from the Owner."
      })
    end

    test "even an Owner cannot answer an open Station-addressed Ask",
         %{owner: owner, member: member, floor: floor, helper: station} do
      order = submit(member, floor)
      lead = runner(owner, order.root_item_id)
      commit(lead, order.root_item_id)
      child = child(lead, order.root_item_id, station)
      helper = runner(owner, child.id)
      commit(helper, child.id)
      ask = ask(helper, child.id)

      assert ask.asked_to.kind == "station"

      assert_forbidden(
        owner,
        "answer",
        %{"ask_id" => ask.id, "answer" => "Branch A"},
        :put,
        "/asks/#{ask.id}/answer",
        %{"answer" => "Branch A"}
      )

      assert {:ok, %{data: [%{state: "open", answer: nil}]}} =
               list_asks(owner, order.id, %{})
    end

    test "a cross-person Member amends, resumes budget, rejects and accepts the persisted root",
         %{
           owner: owner,
           member: submitter,
           viewer: viewer,
           floor: floor,
           projections: projections
         } do
      member = person(:member)
      order = submit(submitter, floor, %{"customer_id" => viewer.subject_id})
      root = order.root_item_id
      runner = runner(owner, root)

      assert {:ok, %{state: "pushed_back"}} =
               act(runner, root, "push_back", %{"reasons" => "Clarify the request."})

      amend = %{"reply" => "Here is the scope.", "request" => "  Revised request.\n"}
      assert_viewer_denied(viewer, order, "amend_work_order", "amend", amend)
      assert_receipt(member, order, "amend_work_order", amend, "in_handoff", 1, 100, 0)
      assert {:ok, updated} = get_item(submitter, root)
      assert updated.request == amend["request"]
      assert_history(projections, member, order, "amended", "reply", amend["reply"])

      commit(runner, root)

      assert {:ok, %{state: "paused", spent_nano: 100}} =
               report_spend(runner, root, %{"amount_nano" => 100, "model" => "test-model"})

      delta = %{"delta_nano" => 10}
      assert_viewer_denied(viewer, order, "add_budget", "change_budget", delta)
      assert_receipt(member, order, "add_budget", delta, "in_work", 1, 110, 100)

      negative = %{"delta_nano" => -1}
      assert_receipt(member, order, "add_budget", negative, "in_work", 1, 109, 100)

      return_for_review(runner, root)
      reject = %{"reason" => "Revise the first section."}
      assert_viewer_denied(viewer, order, "reject_work_order", "reject", reject)
      assert_receipt(member, order, "reject_work_order", reject, "in_work", 2, 109, 100)
      assert_history(projections, member, order, "rejected", "reason", reject["reason"])

      assert {:ok, %{attempt: 2, returned_attempt: 1, result: "Ready for review."}} =
               get_item(member, root)

      return_for_review(runner, root)
      assert_viewer_denied(viewer, order, "accept_work_order", "accept", %{})
      assert_receipt(member, order, "accept_work_order", %{}, "accepted", 2, 109, 100)

      assert {:error, {:rule, message}} =
               call(member, "accept_work_order", %{"work_order_id" => order.id})

      assert message =~ "accepted"
    end

    test "amending work or paused work clears commitment and resets rounds",
         %{owner: owner, member: member, floor: floor} do
      for state <- ["in_work", "paused"] do
        order = submit(member, floor, %{"acceptance" => "Original acceptance"})
        root = order.root_item_id
        runner = runner(owner, root)

        assert {:ok, %{state: "pushed_back"}} =
                 act(runner, root, "push_back", %{"reasons" => "Clarify the request."})

        first_reply = %{"reply" => "First revision."}
        assert_receipt(member, order, "amend_work_order", first_reply, "in_handoff", 1, 100, 0)
        commit(runner, root)

        spent =
          if state == "paused" do
            assert {:ok, %{state: "paused"}} =
                     report_spend(runner, root, %{
                       "amount_nano" => 100,
                       "model" => "test-model"
                     })

            100
          else
            0
          end

        assert {:ok, %{state: ^state, commitment: "Ready", push_back_count: 1}} =
                 get_item(member, root)

        reply = %{
          "reply" => "Second revision.",
          "title" => nil,
          "request" => order_attrs(floor)["request"]
        }

        assert_receipt(member, order, "amend_work_order", reply, "in_handoff", 1, 100, spent)

        assert {:ok,
                %{
                  title: "Delivery",
                  acceptance: "Original acceptance",
                  commitment: nil,
                  push_back_count: 0
                }} =
                 get_item(member, root)
      end
    end

    test "cancel uses the order ID and cancels open descendants",
         %{
           owner: owner,
           member: submitter,
           viewer: viewer,
           floor: floor,
           helper: station,
           projections: projections
         } do
      order = submit(submitter, floor)
      root = order.root_item_id
      lead = runner(owner, root)
      commit(lead, root)
      child = child(lead, root, station)
      member = person(:member)

      for invalid_id <- [root, child.id] do
        assert_invalid(
          member,
          "cancel_work_order",
          %{"work_order_id" => invalid_id},
          :work_order_id
        )
      end

      assert {:ok, %{state: "in_work"}} = get_item(member, root)
      assert {:ok, %{state: "in_handoff"}} = get_item(member, child.id)

      args = %{"reason" => "Delivery is no longer needed."}
      assert_viewer_denied(viewer, order, "cancel_work_order", "cancel", args)
      assert_receipt(member, order, "cancel_work_order", args, "cancelled", 1, 100, 0)
      assert {:ok, %{state: "cancelled"}} = get_item(submitter, child.id)
      assert_history(projections, member, order, "cancelled", "reason", args["reason"])
    end
  end

  defp assert_invalid(person, tool, args, field) do
    assert {:error, %Ecto.Changeset{errors: errors}} = call(person, tool, args)
    assert Keyword.has_key?(errors, field)
    Keyword.get_values(errors, field)
  end

  defp floor(owner, name) do
    assert {:ok, floor} = CrossContext.create_floor(owner, %{"name" => name})
    floor
  end

  defp person(role), do: role |> AcceptanceFixtures.person() |> Accounts.scope_for_user()

  defp order_attrs(floor) do
    %{
      "floor_id" => floor.id,
      "title" => "Delivery",
      "request" => "  Prepare the delivery.\nInclude the notes.",
      "budget_nano" => 100
    }
  end

  defp submit(person, floor, extra \\ %{}) do
    assert {:ok, work_order} =
             Evented.submit_work_order(person, Map.merge(order_attrs(floor), extra))

    %{id: to_string(work_order.id), root_item_id: to_string(work_order.root_work_item_id)}
  end

  defp get_order(scope, id) do
    with {:ok, work_order} <- Evented.get_work_order(scope, id),
         do: {:ok, WorkJson.work_order_detail({work_order, false})}
  end

  defp get_item(scope, id) do
    with {:ok, item} <- Evented.get_work_item(scope, id),
         do: {:ok, WorkJson.work_item_detail({item, false}, scope)}
  end

  defp act(scope, id, action, attrs) do
    with {:ok, _item} <- Evented.act(scope, id, action, attrs), do: get_item(scope, id)
  end

  defp report_spend(runner, id, attrs) do
    with {:ok, _state} <- Evented.report_spend(runner, id, attrs), do: get_item(runner, id)
  end

  defp list_asks(scope, order_id, page) do
    with {:ok, page} <- Evented.list_asks(scope, order_id, page),
         do: {:ok, %{page | data: Enum.map(page.data, &WorkJson.ask/1)}}
  end

  defp runner(owner, item_id) do
    assert {:ok, runtime} =
             owner.user
             |> AcceptanceFixtures.runtime_fixture()
             |> CrossContext.authenticate_token()

    assert {:ok, %{token: token}} = Evented.mint_runner_token(runtime, item_id, %{"run" => 1})
    assert {:ok, runner} = CrossContext.authenticate_token(token)
    runner
  end

  defp child(lead, root, station) do
    assert {:ok, child} =
             Evented.create_child(lead, root, %{
               "supplying_station_id" => station.id,
               "title" => "Check the notes",
               "request" => "Verify the release notes.",
               "budget_nano" => 20
             })

    %{id: to_string(child.id)}
  end

  defp commit(runner, root) do
    assert {:ok, %{state: "in_work"}} = act(runner, root, "commit", %{"understanding" => "Ready"})
  end

  defp return_for_review(runner, root) do
    assert {:ok, %{state: "in_review"}} =
             act(runner, root, "return", %{"result" => "Ready for review."})
  end

  defp ask(runner, item_id) do
    assert {:ok, ask} =
             Evented.post_ask(runner, item_id, %{"text" => "Which release?", "wait" => false})

    assert %{state: "open"} = ask = WorkJson.ask(ask)
    ask
  end

  defp assert_answer(person, order, ask, args) do
    id = ask.id
    answerer = person.subject_id
    answer = args["answer"]

    assert {:ok,
            %{
              "ask_id" => ^id,
              "state" => "answered",
              "answered_by" => %{"kind" => "user", "id" => ^answerer},
              "answer" => ^answer,
              "answered_at" => answered_at
            } = payload} = call(person, "answer", args)

    assert {:ok, _, 0} = DateTime.from_iso8601(answered_at)

    assert {:ok, %{data: answered}} =
             list_asks(person, order.id, %{"state" => "answered"})

    assert %{item_id: root} = persisted = Enum.find(answered, &(&1.id == id))
    assert root == order.root_item_id

    assert payload ==
             persisted
             |> json_keys()
             |> Map.take(~w(state answered_by answer answered_at))
             |> Map.put("ask_id", id)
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
    assert {:error, reason} = call(person, tool, args)
    assert reason == :forbidden or match?({:forbidden, _}, reason)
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
             get_item(person, order.root_item_id)
  end

  defp assert_history(projections, person, order, kind, key, value) do
    WorkProjections.settle(projections)
    assert {:ok, %{data: events}} = Evented.list_history(person, order.id, %{"kind" => kind})
    events = Enum.map(events, &WorkJson.history_entry/1)
    root_id = order.root_item_id
    assert %{detail: %{^key => ^value}} = Enum.find(events, &(&1.work_item_id == root_id))
  end

  defp call(scope, name, args) do
    case Tools.call(scope, name, args) do
      {:ok, payload} -> {:ok, json_keys(payload)}
      {:error, _} = error -> error
    end
  end

  defp json_keys(value), do: value |> JSON.encode!() |> JSON.decode!()
end
