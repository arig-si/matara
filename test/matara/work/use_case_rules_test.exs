defmodule Matara.Work.UseCaseRulesTest do
  use Matara.DataCase, async: true

  alias Matara.{AcceptanceFixtures, Accounts, CrossContext, Revisions, Work}
  alias Matara.Access.{AccessToken, Scope}

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.person(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.person(:member))
    viewer = Accounts.scope_for_user(AcceptanceFixtures.person(:viewer))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Rules"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    [_lead, build] =
      for name <- ["lead", "build"] do
        attrs = %{"group_id" => group.id, "name" => name}
        {:ok, station} = Revisions.create_station(owner, floor.default_revision_id, attrs)
        station
      end

    attrs = %{
      "floor_id" => floor.id,
      "title" => "Delivery",
      "request" => "Prepare the delivery",
      "budget_nano" => 100
    }

    {:ok, %{id: order, root_item_id: item}} = Work.submit_order(member, attrs)

    {:ok, runtime} =
      CrossContext.authenticate_token(AcceptanceFixtures.runtime_fixture(owner.user))

    {:ok, %{token: token}} = Work.mint_runner_token(runtime, item, %{"run" => 1})
    {:ok, %Scope{} = runner} = authenticate_runner(token)

    %{
      owner: owner,
      member: member,
      viewer: viewer,
      floor: floor.id,
      station: build.id,
      order: order,
      item: item,
      attrs: attrs,
      runtime: runtime,
      runner: runner,
      stranger: %Scope{runner | station_id: Ecto.UUID.generate()}
    }
  end

  describe "Orders" do
    test "members of the install may submit an order", ctx do
      assert {:ok, _} = Work.submit_order(ctx.owner, ctx.attrs)
      assert {:error, :forbidden} = Work.submit_order(ctx.viewer, ctx.attrs)
      assert {:error, :forbidden} = Work.submit_order(ctx.runner, ctx.attrs)
      assert {:error, :forbidden} = Work.submit_order(ctx.runtime, ctx.attrs)
    end
  end

  describe "Items" do
    test "people read children; a runner reads only its own", ctx do
      assert {:ok, %{data: []}} = Work.list_children(ctx.owner, ctx.item, %{})
      assert {:ok, %{data: []}} = Work.list_children(ctx.runner, ctx.item, %{})
      assert {:error, :forbidden} = Work.list_children(ctx.stranger, ctx.item, %{})
    end

    test "only the supplier sees the budget and reports spend", ctx do
      assert {:ok, %{children: []}} = Work.budget(ctx.runner, ctx.item)
      assert {:error, :forbidden} = Work.budget(ctx.owner, ctx.item)
      assert {:error, :forbidden} = Work.budget(ctx.stranger, ctx.item)

      spend = %{"amount_nano" => 0}
      assert {:ok, _} = Work.report_spend(ctx.runner, ctx.item, spend)
      assert {:error, :forbidden} = Work.report_spend(ctx.owner, ctx.item, spend)
      assert {:error, :forbidden} = Work.report_spend(ctx.stranger, ctx.item, spend)
    end

    test "only the supplier creates a child", ctx do
      child = %{"title" => "Part", "request" => "Do a part", "budget_nano" => 1}
      assert {:error, :forbidden} = Work.create_child(ctx.owner, ctx.item, child)
      assert {:error, :forbidden} = Work.create_child(ctx.stranger, ctx.item, child)
      assert {:error, %Ecto.Changeset{}} = Work.create_child(ctx.runner, ctx.item, child)
    end
  end

  describe "Asks" do
    setup ctx do
      {:ok, _} = Work.act(ctx.runner, ctx.item, "commit", %{"understanding" => "Ready"})

      child = Map.put(ctx.attrs, "supplying_station_id", ctx.station)

      {:ok, %{id: child}} =
        Work.create_child(ctx.runner, ctx.item, %{child | "budget_nano" => 1})

      {:ok, %{token: token}} = Work.mint_runner_token(ctx.runtime, child, %{"run" => 1})
      {:ok, child_runner} = authenticate_runner(token)

      %{child: child, child_runner: child_runner}
    end

    test "only the supplier and the customer's runner may ask", ctx do
      attrs = %{"text" => "Which release?"}

      assert {:ok, %{asked_to: %{kind: "user"}}} = Work.ask(ctx.runner, ctx.item, attrs)

      assert {:ok, %{asked_to: %{kind: "station"}}} =
               Work.ask(ctx.child_runner, ctx.child, attrs)

      assert {:ok, %{asked_to: %{kind: "station", id: station}}} =
               Work.ask(ctx.runner, ctx.child, attrs)

      assert station == ctx.station

      assert {:error, :forbidden} = Work.ask(ctx.stranger, ctx.item, attrs)
      assert {:error, :forbidden} = Work.ask(ctx.stranger, ctx.child, attrs)
      assert {:error, {:rule, _}} = Work.ask(ctx.child_runner, ctx.item, attrs)
      assert {:error, :forbidden} = Work.ask(ctx.owner, ctx.item, attrs)
      assert {:error, :forbidden} = Work.ask(ctx.member, ctx.item, attrs)
      assert {:error, :not_found} = Work.ask(ctx.runtime, ctx.item, attrs)
    end

    test "only the recipient may answer", ctx do
      question = %{"text" => "Which release?"}
      {:ok, %{id: to_user}} = Work.ask(ctx.runner, ctx.item, question)
      {:ok, %{id: to_customer}} = Work.ask(ctx.child_runner, ctx.child, question)
      {:ok, %{id: to_supplier}} = Work.ask(ctx.runner, ctx.child, question)
      reply = %{"answer" => "The latest."}

      assert {:error, :forbidden} = Work.answer_ask(ctx.viewer, to_user, reply)
      assert {:error, :forbidden} = Work.answer_ask(ctx.owner, to_customer, reply)
      assert {:error, :not_found} = Work.answer_ask(ctx.runtime, to_user, reply)
      assert {:error, {:rule, _}} = Work.answer_ask(ctx.runner, to_user, reply)
      assert {:error, {:rule, _}} = Work.answer_ask(ctx.child_runner, to_customer, reply)
      assert {:error, {:rule, _}} = Work.answer_ask(ctx.runner, to_supplier, reply)

      assert {:ok, %{state: "answered"}} = Work.answer_ask(ctx.member, to_user, reply)
      assert {:ok, %{state: "answered"}} = Work.answer_ask(ctx.runner, to_customer, reply)
      assert {:ok, %{state: "answered"}} = Work.answer_ask(ctx.child_runner, to_supplier, reply)
    end
  end

  describe "Attachments" do
    test "only the supplier reads an input file", ctx do
      sha = String.duplicate("a", 64)
      assert {:error, :not_found} = Work.get_input_file(ctx.runner, ctx.item, sha)
      assert {:error, :forbidden} = Work.get_input_file(ctx.owner, ctx.item, sha)
      assert {:error, :forbidden} = Work.get_input_file(ctx.stranger, ctx.item, sha)
    end
  end

  describe "Repositories" do
    test "people fetch, runners fetch and push", ctx do
      access = &Work.access_repository(&1, ctx.order, "code", &2)
      assert {:error, {:unknown_repository, _, "code"}} = access.(ctx.owner, "upload-pack")
      assert {:error, :forbidden} = access.(ctx.owner, "receive-pack")
      assert {:error, {:unknown_repository, _, "code"}} = access.(ctx.runner, "receive-pack")
      assert {:error, :forbidden} = access.(ctx.runtime, "upload-pack")
    end

    test "only the supplier creates a repository", ctx do
      assert {:error, :forbidden} = Work.create_repository(ctx.owner, ctx.item, %{})
      assert {:error, :forbidden} = Work.create_repository(ctx.stranger, ctx.item, %{})
      assert {:error, %Ecto.Changeset{}} = Work.create_repository(ctx.runner, ctx.item, %{})
    end
  end

  describe "ApprovalRequests" do
    test "people list approval requests", ctx do
      assert {:ok, %{data: []}} = Work.list_approval_requests(ctx.owner, %{})
      assert {:error, :forbidden} = Work.list_approval_requests(ctx.runner, %{})
      assert Work.needs_you_order_count(ctx.runner) == 0
    end

    test "only the supplier raises one", ctx do
      attrs = %{}
      assert {:error, :forbidden} = Work.raise_approval_request(ctx.owner, ctx.item, attrs)
      assert {:error, :forbidden} = Work.raise_approval_request(ctx.stranger, ctx.item, attrs)

      assert {:error, %Ecto.Changeset{}} =
               Work.raise_approval_request(ctx.runner, ctx.item, attrs)
    end
  end

  describe "ApprovalSessions" do
    test "only the supplier reads the approval wake revision", ctx do
      assert {:ok, _} = Work.approval_wake_revision(ctx.runner, ctx.item)
      assert {:error, :forbidden} = Work.approval_wake_revision(ctx.owner, ctx.item)
      assert {:error, :forbidden} = Work.approval_wake_revision(ctx.stranger, ctx.item)
    end

    test "only the supplier reads the approval session", ctx do
      params = %{"run" => "0"}
      assert {:ok, %{epoch: _}} = Work.get_approval_session(ctx.runner, ctx.item, params)
      assert {:error, :forbidden} = Work.get_approval_session(ctx.owner, ctx.item, params)
      assert {:error, :forbidden} = Work.get_approval_session(ctx.stranger, ctx.item, params)
    end
  end

  describe "Runs" do
    test "the Runtime lists runs and reports actual state", ctx do
      assert {:ok, %{data: _}} = Work.list_runs(ctx.runtime, ctx.floor, %{})
      assert {:error, :forbidden} = Work.list_runs(ctx.owner, ctx.floor, %{})
      assert {:error, :forbidden} = Work.list_runs(ctx.runner, ctx.floor, %{})

      actual = %{"value" => "running", "run" => 1}
      assert {:ok, _} = Work.report_actual(ctx.runtime, ctx.item, actual)
      assert {:error, :forbidden} = Work.report_actual(ctx.runner, ctx.item, actual)
    end

    test "only the supplier reads its agent view and parks", ctx do
      assert {:ok, %{work_item_id: _}} = Work.agent_view(ctx.runner, ctx.item)
      assert {:error, :forbidden} = Work.agent_view(ctx.owner, ctx.item)
      assert {:error, :forbidden} = Work.agent_view(ctx.stranger, ctx.item)

      assert {:ok, nil} = Work.park_runner(ctx.runner, ctx.item)
      assert {:error, :forbidden} = Work.park_runner(ctx.owner, ctx.item)
      assert {:error, :forbidden} = Work.park_runner(ctx.stranger, ctx.item)
    end

    test "runners and the system resolve extensions", ctx do
      assert {:error, :undeclared_extension} =
               Work.extension_for_runner(ctx.runner, ctx.item, "example.com")

      assert {:error, :not_found} =
               Work.extension_for_runner(Scope.system(), ctx.item, "example.com")

      assert {:error, :forbidden} = Work.extension_for_runner(ctx.owner, ctx.item, "example.com")

      assert {:error, :forbidden} =
               Work.extension_for_runner(ctx.runtime, ctx.item, "example.com")
    end
  end

  describe "Heartbeats" do
    test "the Runtime reports floor heartbeats", ctx do
      beats = %{"runners" => []}
      assert {:ok, %{}} = Work.report_heartbeat(ctx.runtime, ctx.floor, beats)
      assert {:error, :forbidden} = Work.report_heartbeat(ctx.runner, ctx.floor, beats)
      assert {:error, :forbidden} = Work.report_heartbeat(ctx.owner, ctx.floor, beats)
    end

    test "only the supplier reports its own heartbeat", ctx do
      beat = %{"run" => 1}
      assert {:ok, _} = Work.report_runner_heartbeat(ctx.runner, ctx.item, beat)
      assert {:error, :forbidden} = Work.report_runner_heartbeat(ctx.owner, ctx.item, beat)
      assert {:error, :forbidden} = Work.report_runner_heartbeat(ctx.stranger, ctx.item, beat)
    end
  end

  describe "Transcripts" do
    test "the supplier appends and people read", ctx do
      part = %{"turn" => 1, "jsonl" => "{}\n"}
      assert {:ok, _} = Work.append_transcript(ctx.runner, ctx.item, part)
      assert {:error, :forbidden} = Work.append_transcript(ctx.owner, ctx.item, part)
      assert {:error, :forbidden} = Work.append_transcript(ctx.stranger, ctx.item, part)

      assert {:ok, [_]} = Work.read_transcript(ctx.owner, ctx.item, nil)
      assert {:error, :forbidden} = Work.read_transcript(ctx.runner, ctx.item, nil)
    end
  end

  describe "RunnerTokens" do
    test "the Runtime mints and admins revoke", ctx do
      assert {:error, :forbidden} = Work.mint_runner_token(ctx.owner, ctx.item, %{"run" => 1})
      assert {:error, :forbidden} = Work.mint_runner_token(ctx.runner, ctx.item, %{"run" => 1})

      token = Repo.get!(AccessToken, ctx.runner.token_id)
      assert {:error, :not_found} = Work.revoke_runner_token(ctx.member, token)
      assert {:error, :not_found} = Work.revoke_runner_token(ctx.runtime, token)
      assert {:ok, _} = Work.revoke_runner_token(ctx.owner, token)
    end
  end

  defp authenticate_runner(raw),
    do: raw |> Matara.Access.Tokens.get_by_raw() |> Work.authenticate_runner_token()
end
