defmodule Matara.Work.ApprovalsTest do
  use Matara.DataCase, async: true

  import Matara.Work, only: [get_approval_request: 2, report_actual: 3]
  alias Matara.{AcceptanceFixtures, Accounts, CrossContext, Revisions, Work}

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.person(:owner))
    submitter = Accounts.scope_for_user(AcceptanceFixtures.person(:member))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Approvals"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    {:ok, _station} =
      Revisions.create_station(owner, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "build"
      })

    attrs = %{
      "floor_id" => floor.id,
      "title" => "Delivery",
      "request" => "Prepare the delivery",
      "budget_nano" => 100
    }

    {:ok, %{id: order, root_item_id: item}} = Work.submit_order(submitter, attrs)

    {:ok, runtime} =
      CrossContext.authenticate_token(AcceptanceFixtures.runtime_fixture(owner.user))

    {:ok, %{token: token}} = Work.mint_runner_token(runtime, item, %{"run" => 1})
    {:ok, runner} = authenticate_runner(token)
    session = claim(runner, item, 0)

    %{
      owner: owner,
      submitter: submitter,
      order: order,
      item: item,
      runtime: runtime,
      runner: runner,
      session: session
    }
  end

  test "a named customer and Owners may answer, with the submitter as fallback", ctx do
    viewer = Accounts.scope_for_user(AcceptanceFixtures.person(:viewer))
    submitter_id = ctx.submitter.subject_id
    viewer_id = viewer.subject_id
    owner_id = ctx.owner.subject_id
    request = raise_request(ctx)

    assert {:ok, %{answered_by_id: ^submitter_id}} = answer(ctx.submitter, request)

    Matara.Work.Order
    |> Repo.get!(ctx.order)
    |> Ecto.Changeset.change(customer_id: viewer_id)
    |> Repo.update!()

    request = raise_request(ctx)
    assert {:error, :not_found} = answer(ctx.submitter, request)
    assert {:error, :not_found} = get_approval_request(ctx.submitter, request.id)
    assert {:error, :forbidden} = answer(ctx.runner, request)
    assert {:ok, %{data: []}} = Work.list_approval_requests(ctx.submitter, %{})
    assert Work.needs_you_order_count(viewer) == 1
    assert {:ok, %{answered_by_id: ^viewer_id}} = answer(viewer, request)
    assert Work.needs_you_order_count(viewer) == 0
    assert {:ok, %{answered_by_id: ^owner_id}} = answer(ctx.owner, raise_request(ctx))
  end

  test "approval events carry the tool name, and the answer carries the action", ctx do
    %{id: answered} = request = raise_request(ctx)
    assert {:ok, _} = answer(ctx.owner, request)
    %{id: closed} = raise_request(ctx)
    assert {:ok, _} = Work.close_approval_request(ctx.runner, ctx.item, closed, ctx.session)
    %{id: lost} = raise_request(ctx)
    assert :ok = Work.release_approval_session(ctx.runner, ctx.item, ctx.session)

    raised = &%{"approval_request_id" => &1, "tool_name" => "record"}

    expected = [
      {"approval_request_raised", raised.(answered)},
      {"approval_request_answered", Map.put(raised.(answered), "action", "reject")},
      {"approval_request_raised", raised.(closed)},
      {"approval_request_closed", Map.put(raised.(closed), "close_reason", "callback_lost")},
      {"approval_request_raised", raised.(lost)},
      {"approval_request_closed", Map.put(raised.(lost), "close_reason", "session_lost")}
    ]

    kinds = "approval_request_raised,approval_request_answered,approval_request_closed"

    assert {:ok, %{data: events}} = Work.list_events(ctx.owner, ctx.order, %{"kind" => kinds})
    assert Enum.map(events, &{&1.kind, &1.detail}) == expected

    assert {:ok, %{data: screen}} = Work.list_screen_events(ctx.owner, ctx.order, %{})

    assert screen
           |> Enum.filter(&String.starts_with?(&1.kind, "approval_request_"))
           |> Enum.reverse()
           |> Enum.map(&{&1.kind, &1.detail}) == expected
  end

  test "only offered actions may be chosen and exactly one concurrent answer wins", ctx do
    request = raise_request(ctx)
    id = request.id

    assert {:error, %Ecto.Changeset{errors: [action: {"must be one of: allow_once, reject", []}]}} =
             Work.answer_approval_request(ctx.owner, id, %{"action" => "allow_for_work_item"})

    assert {:ok, %{approval_waiting: true}} = get_item(ctx.submitter, ctx.item)
    assert {:ok, %{approval_waiting: true}} = get_order(ctx.submitter, ctx.order)

    assert {:ok, %{data: [%{approval_waiting: true}]}} =
             list_items(ctx.submitter, ctx.order, %{})

    results =
      [ctx.owner, ctx.submitter]
      |> Task.async_stream(&answer(&1, request))
      |> Enum.map(fn {:ok, result} -> result end)

    assert [{:ok, %{state: "answered", action: "reject", answered_at: at, closed_at: at}}] =
             Enum.filter(results, &match?({:ok, _}, &1))

    assert {:error, {:rule, "ApprovalRequest was already answered"}} in results
    assert {:ok, %{approval_waiting: false}} = get_order(ctx.submitter, ctx.order)

    assert {:ok, %{data: [%{seq: seq, detail: %{"approval_request_id" => ^id}}]}} =
             Work.list_events(ctx.owner, ctx.order, %{"kind" => "approval_request_answered"})

    assert {:ok, ^seq} = Work.approval_wake_revision(ctx.runner, ctx.item)
  end

  test "a same-generation replacement closes waiting and fences answered callbacks", ctx do
    answered = raise_request(ctx)
    assert {:ok, %{state: "answered"}} = answer(ctx.owner, answered)
    waiting = raise_request(ctx)

    assert {:ok, _} =
             Work.report_session(
               ctx.runner,
               ctx.item,
               Map.merge(ctx.session, %{
                 "status" => "waiting",
                 "waiting_for" => "approval",
                 "turn" => 1
               })
             )

    next = claim(ctx.runner, ctx.item, 0)

    assert {:ok, %{session: nil, approval_waiting: false}} =
             get_item(ctx.owner, ctx.item)

    assert {:ok, %{state: "closed", close_reason: "session_lost"}} =
             get_approval_request(ctx.owner, waiting.id)

    assert {:error, {:rule, "ApprovalRequest closed: session lost"}} = answer(ctx.owner, waiting)

    assert {:error, {:rule, "Approval session was replaced"}} =
             Work.get_runner_approval_request(ctx.runner, ctx.item, answered.id, ctx.session)

    assert {:error, {:rule, "Approval session was replaced"}} =
             Work.release_approval_session(ctx.runner, ctx.item, ctx.session)

    assert :ok = Work.release_approval_session(ctx.runner, ctx.item, next)
  end

  test "revoking a runner token retires its approval session and broadcasts once", ctx do
    token_id = ctx.runner.token_id
    waiting = raise_request(ctx)
    :ok = Matara.Access.Tokens.subscribe(token_id)

    assert {:error, :not_found} = Accounts.revoke_token(ctx.owner, token_id)
    assert {:error, :not_found} = Accounts.refresh_scope(ctx.runner)
    assert {:ok, _scope} = Work.refresh_runner_scope(ctx.runner)
    refute_received :token_revoked

    assert {:ok, %{id: ^token_id, kind: :runner}} = revoke_runner_token(ctx.owner, token_id)
    assert_received :token_revoked
    refute_received :token_revoked

    assert {:ok, %{state: "closed", close_reason: "session_lost"}} =
             get_approval_request(ctx.owner, waiting.id)

    assert {:error, :not_found} = revoke_runner_token(ctx.owner, token_id)
  end

  test "a waited Ask preserves the callback until Actual ends the run", ctx do
    assert {:ok, _} = Work.act(ctx.runner, ctx.item, "commit", %{"understanding" => "Ready"})

    assert {:ok, _} =
             report_actual(ctx.runtime, ctx.item, %{"value" => "running", "run" => 0})

    request = raise_request(ctx)

    assert {:ok, _} =
             Work.ask(ctx.runner, ctx.item, %{"text" => "Which release?", "wait" => true})

    assert {:ok, _} =
             report_actual(ctx.runtime, ctx.item, %{
               "value" => "waiting",
               "run" => 0,
               "waiting_for" => "ask"
             })

    assert {:ok, %{state: "answered"}} = answer(ctx.submitter, request)
    request = raise_request(ctx)

    assert {:ok, _} =
             report_actual(ctx.runtime, ctx.item, %{"value" => "stopped", "run" => 0})

    assert {:ok, %{state: "closed", close_reason: "run_ended"}} =
             get_approval_request(ctx.owner, request.id)
  end

  defp claim(runner, item, run) do
    assert {:ok, %{epoch: epoch}} =
             Work.get_approval_session(runner, item, %{"run" => to_string(run)})

    session = %{"run" => run, "runner_session_id" => Ecto.UUID.generate()}
    claim = Map.put(session, "expected_epoch", epoch)
    session_id = session["runner_session_id"]

    assert {:ok, %{runner_session_id: ^session_id} = receipt} =
             Work.claim_approval_session(runner, item, claim)

    assert {:ok, ^receipt} = Work.claim_approval_session(runner, item, claim)
    session
  end

  defp raise_request(ctx) do
    attrs =
      Map.merge(ctx.session, %{
        "request_id" => Ecto.UUID.generate(),
        "tool_name" => "record",
        "title" => "Record a label",
        "arguments" => ["value", %{"key" => nil}],
        "offered_actions" => ["reject", "allow_once"]
      })

    assert {:ok, :created,
            %{state: "waiting", offered_actions: ["allow_once", "reject"]} = request} =
             Work.raise_approval_request(ctx.runner, ctx.item, attrs)

    assert {:ok, :existing, ^request} =
             Work.raise_approval_request(
               ctx.runner,
               ctx.item,
               Map.put(attrs, "offered_actions", ["allow_once", "reject"])
             )

    request
  end

  defp answer(scope, request),
    do: Work.answer_approval_request(scope, request.id, %{"action" => "reject"})

  defp authenticate_runner(raw),
    do: raw |> Matara.Access.Tokens.get_by_raw() |> Work.authenticate_runner_token()

  defp get_item(scope, id) do
    with {:ok, item} <- Work.get_item(scope, id),
         do: {:ok, Map.put(item, :approval_waiting, waiting?(item.id))}
  end

  defp get_order(scope, id) do
    with {:ok, order} <- Work.get_order(scope, id),
         do: {:ok, Map.put(order, :approval_waiting, Work.order_approval_waiting?(order.id))}
  end

  defp list_items(scope, id, page) do
    with {:ok, page} <- Work.list_items(scope, id, page),
         do:
           {:ok,
            %{page | data: Enum.map(page.data, &Map.put(&1, :approval_waiting, waiting?(&1.id)))}}
  end

  defp waiting?(item_id), do: MapSet.member?(Work.approval_waiting_item_ids([item_id]), item_id)

  defp revoke_runner_token(scope, id) do
    case Matara.Access.Tokens.get(id) do
      %Matara.Access.AccessToken{kind: :runner} = token -> Work.revoke_runner_token(scope, token)
      _ -> {:error, :not_found}
    end
  end
end
