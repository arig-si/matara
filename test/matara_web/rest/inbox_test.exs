defmodule MataraWeb.Rest.InboxTest do
  use Matara.DataCase, async: false

  import Matara.AcceptanceFixtures,
    only: [
      user_token: 1,
      request: 4,
      resource: 4,
      resource: 3,
      runtime_request: 4,
      runtime_resource: 3,
      runtime_resource: 4
    ]

  import Matara.Work, only: [read_inbox: 2, list_unread_entries: 2]
  import Phoenix.ConnTest, only: [assert_error_sent: 2, json_response: 2]

  alias Matara.AcceptanceFixtures
  alias Matara.Access.AccessToken
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Revisions
  alias Matara.Work
  alias Matara.Work.Views.WorkItemInbox
  alias Matara.WorkSubscribers

  setup do
    subscribers = WorkSubscribers.start()
    customer = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    {:ok, floor} = CrossContext.create_floor(customer, %{"name" => "Inbox fixtures"})
    {:ok, %{data: [group]}} = Revisions.list_groups(customer, floor.default_revision_id, %{})

    {:ok, _station} =
      ByID.create_station(customer, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "supplier"
      })

    {:ok, work_order, _version} =
      Work.submit_work_order(customer, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Read the input",
        "budget_nano" => 1_000_000_000
      })

    item_id = to_string(work_order.root_work_item_id)

    {:ok, %{token: runtime_token}} = Accounts.issue_runtime_token(customer.user.email)
    {:ok, %{token: token}} = mint_worker_token(item_id)
    {:ok, runner} = CrossContext.authenticate_token(token)

    %{
      subscribers: subscribers,
      customer: customer,
      runner: runner,
      item_id: item_id,
      token: token,
      runtime: runtime_token
    }
  end

  test "approval routes require a bearer and refuse the runtime", %{runtime: runtime} do
    id = Ecto.UUID.generate()
    approval = "/approval-requests/#{id}"

    for {method, path} <- [
          {:get, "/approval-requests"},
          {:get, approval},
          {:put, approval <> "/answer"}
        ] do
      assert %{"errors" => %{"detail" => "Authentication required"}} =
               "invalid" |> request(method, path, %{}) |> json_response(401)

      assert %{"errors" => %{"detail" => detail}} =
               runtime |> request(method, path, %{}) |> json_response(403)

      assert detail =~ "Only a user can call this route."
    end
  end

  test "an answer becomes an ordered inbox entry and reading advances History's cursor", ctx do
    %{customer: customer, runner: runner, item_id: id, subscribers: subscribers} = ctx
    assert {:ok, ask} = Work.post_ask(runner, id, %{"text" => "Which input?"})
    WorkSubscribers.settle(subscribers)
    assert {:ok, %{entries: [], pending: 0}} = list_unread_entries(runner, id)

    assert {:ok, _, _version} =
             Work.answer_ask(customer, to_string(ask.id), %{"answer" => "The brief."})

    WorkSubscribers.settle(subscribers)
    assert {:ok, %{entries: [_]}} = list_unread_entries(runner, id)

    assert {:ok, %{entries: [%{position: position, text: text}], pending: 0, text: batch}} =
             read_inbox(runner, id)

    assert text ==
             "Answer to your Ask #{ask.id}, from #{customer.user.email}:\nThe brief."

    assert batch == "1 new, oldest first:\n\n1. #{text}"
    assert Repo.get!(WorkItemInbox, id).read_up_to == position
    assert {:ok, %{entries: [], pending: 0}} = list_unread_entries(runner, id)
    assert {:ok, %{entries: [], text: "Nothing new."}} = read_inbox(runner, id)
  end

  test "REST clears a Blocker", %{customer: customer, runner: runner, item_id: id} do
    {:ok, blocker} = Work.raise_blocker(runner, id, %{"reason" => "needs_access"})
    owner = user_token(customer.user).token
    path = "/items/#{id}/blockers/#{blocker.id}/clear"

    assert %{"data" => %{"cleared_at" => cleared_at}} =
             owner |> request(:post, path, %{}) |> json_response(200)

    assert cleared_at
  end

  test "a malformed path ID is not found", %{customer: customer} do
    owner = user_token(customer.user).token

    assert_error_sent 404, fn -> request(owner, :get, "/orders/nonsense", %{}) end
  end

  test "wake streams state, a repeated positive count after zero, and cancellation", ctx do
    %{customer: customer, runner: runner, item_id: id, token: token} = ctx
    act = fn scope, action, attrs -> act(ctx, scope, action, attrs) end
    server = start_supervised!({Bandit, plug: MataraWeb.Endpoint, port: 0, startup_log: false})
    {:ok, {_address, port}} = ThousandIsland.listener_info(server)
    url = "http://127.0.0.1:#{port}/runtime/v1/runner/wake"
    headers = [authorization: "Bearer #{token}", accept: "text/event-stream"]

    stream = Req.get!(url, headers: headers, into: :self)
    assert stream.status == 200
    assert ["text/event-stream" <> _] = Req.Response.get_header(stream, "content-type")
    baseline = frame("approval_changed", %{revision: 0})
    await_frames(stream, frame("state", %{state: "in_handoff"}) <> baseline)

    act.(customer, "change_budget", %{"delta_nano" => 1})
    await_frames(stream, frame("inbox", %{pending: 1}))
    assert {:ok, %{pending: 0}} = read_inbox(runner, id)

    for _ <- 1..2 do
      act.(runner, "commit", %{"understanding" => "Ready"})
      await_frames(stream, frame("state", %{state: "in_work"}))
      act.(customer, "amend", %{"reply" => "Clarified"})

      await_frames(
        stream,
        frame("state", %{state: "in_handoff"}) <> frame("inbox", %{pending: 1})
      )

      assert {:ok, %{pending: 0}} = read_inbox(runner, id)
    end

    act.(customer, "cancel", %{})

    terminal = frame("state", %{state: "cancelled"}) <> frame("cancelled", %{state: "cancelled"})
    await_frames(stream, terminal)
    assert next_chunk(stream) == [:done]

    body = Req.get!(url, headers: headers).body

    assert body ==
             frame("state", %{state: "cancelled"}) <>
               baseline <> frame("cancelled", %{state: "cancelled"})
  end

  test "wake ends the stream when its runner token is gone without a revocation notice", ctx do
    %{runner: runner, token: token} = ctx
    server = start_supervised!({Bandit, plug: MataraWeb.Endpoint, port: 0, startup_log: false})
    {:ok, {_address, port}} = ThousandIsland.listener_info(server)
    url = "http://127.0.0.1:#{port}/runtime/v1/runner/wake"
    headers = [authorization: "Bearer #{token}", accept: "text/event-stream"]

    stream = Req.get!(url, headers: headers, into: :self)
    assert stream.status == 200

    await_frames(
      stream,
      frame("state", %{state: "in_handoff"}) <> frame("approval_changed", %{revision: 0})
    )

    Repo.delete_all(from token in AccessToken, where: token.id == ^runner.token_id)

    assert next_chunk(stream) == [:done]
  end

  test "REST approvals notify wake clients on answer and supply the revision on reconnect", %{
    customer: customer,
    item_id: item_id,
    runner: %{token_id: token_id},
    runtime: runtime,
    token: runner
  } do
    owner = user_token(customer.user).token
    item_path = "/items/#{item_id}"
    requests_path = "/runner/approval-requests"
    human_path = "/approval-requests"

    server = start_supervised!({Bandit, plug: MataraWeb.Endpoint, port: 0, startup_log: false})
    {:ok, {_address, port}} = ThousandIsland.listener_info(server)
    url = "http://127.0.0.1:#{port}/runtime/v1/runner/wake"
    headers = [authorization: "Bearer #{runner}", accept: "text/event-stream"]
    stream = Req.get!(url, headers: headers, into: :self)
    initial_state = frame("state", %{state: "in_handoff"})
    await_frames(stream, initial_state <> frame("approval_changed", %{revision: 0}))

    raise_body = %{
      "run" => 1,
      "request_id" => Ecto.UUID.generate(),
      "tool_name" => "fixture",
      "title" => "Record fixture",
      "arguments" => [%{"value" => nil}, 42],
      "reason" => nil,
      "offered_actions" => ["allow_once", "reject"]
    }

    assert %{"id" => id, "state" => "waiting", "arguments" => [%{"value" => nil}, 42]} =
             waiting = runtime_resource(runner, :post, requests_path, raise_body)

    assert %{"data" => ^waiting} =
             runner |> runtime_request(:post, requests_path, raise_body) |> json_response(200)

    assert runner |> request(:get, human_path, %{}) |> json_response(403)
    assert owner |> runtime_request(:get, "#{requests_path}/#{id}", %{}) |> json_response(403)

    assert %{"data" => [listed], "next_after" => nil} =
             owner |> request(:get, human_path <> "?limit=1", %{}) |> json_response(200)

    assert %{"station_name" => _} = listed
    assert Map.drop(listed, ["station_id", "station_name"]) == waiting
    assert resource(owner, :get, "#{human_path}/#{id}") == listed
    assert runtime_resource(runner, :get, "#{requests_path}/#{id}?run=1") == waiting

    report = %{"status" => "waiting", "waiting_for" => "approval", "turn" => 2, "run" => 1}

    assert %{"session" => %{"waiting_for" => "approval", "turn" => 2}} =
             runtime_resource(runner, :put, "/runner/session", report)

    answer_path = "#{human_path}/#{id}/answer"

    assert %{"errors" => %{"action" => ["must be one of: allow_once, reject"]}} =
             owner
             |> request(:put, answer_path, %{"action" => "allow_for_work_item"})
             |> json_response(422)

    answer = %{"action" => "reject"}

    assert %{"state" => "answered", "action" => "reject"} =
             answered = resource(owner, :put, answer_path, answer)

    assert owner |> request(:put, answer_path, answer) |> json_response(409)
    assert runtime_resource(runner, :get, "#{requests_path}/#{id}?run=1") == answered

    assert runtime_resource(runner, :put, "#{requests_path}/#{id}/close", %{"run" => 1}) ==
             answered

    revision = next_approval_revision(stream)
    assert revision > 0

    reconnect = Req.get!(url, headers: headers, into: :self)
    await_frames(reconnect, initial_state <> frame("approval_changed", %{revision: revision}))

    next_body = Map.put(raise_body, "request_id", Ecto.UUID.generate())
    assert %{"id" => next_id} = runtime_resource(runner, :post, requests_path, next_body)

    assert %{"state" => "closed", "close_reason" => "callback_lost"} =
             runtime_resource(runner, :put, "#{requests_path}/#{next_id}/close", %{"run" => 1})

    closed_revision = next_approval_revision(reconnect)
    assert closed_revision > revision
    assert next_approval_revision(stream) == closed_revision

    runtime_resource(runtime, :put, item_path <> "/run/state", %{"value" => "running", "run" => 2})

    assert %{"errors" => %{"detail" => "Approval run ended"}} =
             runner
             |> runtime_request(:get, "#{requests_path}/#{id}?run=1", %{})
             |> json_response(409)

    assert {:ok, _} = CrossContext.revoke_token(customer, token_id)
    assert next_chunk(stream) == [:done]
    assert next_chunk(reconnect) == [:done]
  end

  defp act(ctx, scope, action, attrs) do
    assert {:ok, _} = Work.act(scope, ctx.item_id, action, attrs)
    WorkSubscribers.settle(ctx.subscribers)
  end

  defp frame(name, data), do: "event: #{name}\ndata: #{JSON.encode!(data)}\n\n"

  defp next_approval_revision(stream) do
    assert [{:data, <<"event: approval_changed\ndata: ", json::binary>>}] = next_chunk(stream)
    assert %{"revision" => revision} = JSON.decode!(String.trim(json))
    revision
  end

  defp await_frames(stream, expected, buffer \\ "") do
    assert [{:data, bytes}] = next_chunk(stream)
    received = buffer <> bytes
    assert String.starts_with?(expected, received)
    if received != expected, do: await_frames(stream, expected, received)
  end

  defp next_chunk(%{body: %{ref: ref}} = stream) do
    assert_receive {^ref, _} = message, 2_000
    assert {:ok, chunks} = Req.parse_message(stream, message)
    chunks
  end
end
