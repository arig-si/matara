defmodule MataraWeb.Rest.InboxTest do
  use Matara.DataCase, async: false

  alias Matara.{AcceptanceFixtures, Accounts, CrossContext, Revisions, WorkProjections}
  alias Matara.Access.AccessToken
  alias Matara.Work.Evented
  alias Matara.Work.Views.WorkItemInbox

  import Matara.AcceptanceFixtures, only: [person_token: 1, request: 4, resource: 4, resource: 3]
  import Matara.Work.Evented, only: [read_inbox: 2, list_unread_entries: 2]
  import Phoenix.ConnTest, only: [json_response: 2]

  setup do
    projections = WorkProjections.start()
    customer = Accounts.scope_for_user(AcceptanceFixtures.person(:owner))
    {:ok, floor} = CrossContext.create_floor(customer, %{"name" => "Inbox fixtures"})
    {:ok, %{data: [group]}} = Revisions.list_groups(customer, floor.default_revision_id, %{})

    {:ok, _station} =
      Revisions.create_station(customer, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "supplier"
      })

    {:ok, work_order} =
      Evented.submit_work_order(customer, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Read the input",
        "budget_nano" => 1_000_000_000
      })

    item_id = to_string(work_order.root_work_item_id)

    {:ok, %{token: runtime_token}} =
      Accounts.issue_runtime_token(customer.user.email)

    {:ok, runtime} = CrossContext.authenticate_token(runtime_token)
    {:ok, %{token: token}} = Evented.mint_runner_token(runtime, item_id, %{"run" => 1})
    {:ok, runner} = CrossContext.authenticate_token(token)

    %{
      projections: projections,
      customer: customer,
      runner: runner,
      item_id: item_id,
      token: token,
      runtime: runtime_token
    }
  end

  test "approval routes require a bearer and preserve runtime exclusion", %{
    item_id: item,
    runtime: runtime
  } do
    id = Ecto.UUID.generate()
    approval = "/approval-requests/#{id}"
    session = "/items/#{item}/approval-session"
    requests = "/items/#{item}/approval-requests"

    for {method, path} <- [
          {:get, "/approval-requests"},
          {:get, approval},
          {:put, approval <> "/answer"},
          {:get, session},
          {:put, session},
          {:delete, session},
          {:post, requests},
          {:get, requests <> "/#{id}"},
          {:put, requests <> "/#{id}/close"}
        ] do
      assert %{"errors" => %{"detail" => "Authentication required"}} =
               request("invalid", method, path, %{}) |> json_response(401)

      assert %{"errors" => %{"detail" => "Not found"}} =
               request(runtime, method, path, %{}) |> json_response(404)
    end
  end

  test "an answer becomes an ordered inbox entry and reading advances History's cursor", ctx do
    %{customer: customer, runner: runner, item_id: id, projections: projections} = ctx
    assert {:ok, ask} = Evented.post_ask(runner, id, %{"text" => "Which input?"})
    WorkProjections.settle(projections)
    assert {:ok, %{entries: [], pending: 0}} = list_unread_entries(runner, id)
    assert {:ok, _} = Evented.answer_ask(customer, to_string(ask.id), %{"answer" => "The brief."})
    WorkProjections.settle(projections)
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

  test "wake streams state, a repeated positive count after zero, and cancellation", ctx do
    %{customer: customer, runner: runner, item_id: id, token: token} = ctx
    act = fn scope, action, attrs -> act(ctx, scope, action, attrs) end
    server = start_supervised!({Bandit, plug: MataraWeb.Endpoint, port: 0, startup_log: false})
    {:ok, {_address, port}} = ThousandIsland.listener_info(server)
    url = "http://127.0.0.1:#{port}/rest/v1/items"
    headers = [authorization: "Bearer #{token}", accept: "text/event-stream"]
    assert Req.get!("#{url}/#{Ecto.UUID.generate()}/wake", headers: headers).status == 404

    stream = Req.get!("#{url}/#{id}/wake", headers: headers, into: :self)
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

    assert Req.get!("#{url}/#{id}/wake", headers: headers).body ==
             frame("state", %{state: "cancelled"}) <>
               baseline <> frame("cancelled", %{state: "cancelled"})
  end

  test "wake ends the stream when its runner token is gone without a revocation notice", ctx do
    %{runner: runner, item_id: id, token: token} = ctx
    server = start_supervised!({Bandit, plug: MataraWeb.Endpoint, port: 0, startup_log: false})
    {:ok, {_address, port}} = ThousandIsland.listener_info(server)
    url = "http://127.0.0.1:#{port}/rest/v1/items/#{id}/wake"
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
    token: runner
  } do
    owner = person_token(customer.user).token
    item_path = "/items/#{item_id}"
    session_path = item_path <> "/approval-session"
    requests_path = item_path <> "/approval-requests"
    human_path = "/approval-requests"
    session_id = Ecto.UUID.generate()
    session = %{"run" => 1, "runner_session_id" => session_id}
    query = "?run=1&runner_session_id=#{session_id}"

    assert %{"epoch" => epoch} = resource(runner, :get, session_path <> "?run=1")
    claim = Map.put(session, "expected_epoch", epoch)
    receipt = Map.put(session, "epoch", epoch + 1)
    assert resource(runner, :put, session_path, claim) == receipt
    assert resource(runner, :put, session_path, claim) == receipt

    server = start_supervised!({Bandit, plug: MataraWeb.Endpoint, port: 0, startup_log: false})
    {:ok, {_address, port}} = ThousandIsland.listener_info(server)
    url = "http://127.0.0.1:#{port}/rest/v1#{item_path}/wake"
    headers = [authorization: "Bearer #{runner}", accept: "text/event-stream"]
    stream = Req.get!(url, headers: headers, into: :self)
    initial_state = frame("state", %{state: "in_handoff"})
    await_frames(stream, initial_state <> frame("approval_changed", %{revision: 0}))

    raise_body =
      Map.merge(session, %{
        "request_id" => Ecto.UUID.generate(),
        "tool_name" => "fixture",
        "title" => "Record fixture",
        "arguments" => [%{"value" => nil}, 42],
        "reason" => nil,
        "offered_actions" => ["allow_once", "reject"]
      })

    assert %{"id" => id, "state" => "waiting", "arguments" => [%{"value" => nil}, 42]} =
             waiting = resource(runner, :post, requests_path, raise_body)

    refute Map.has_key?(waiting, "runner_session_id")

    assert %{"data" => ^waiting} =
             request(runner, :post, requests_path, raise_body) |> json_response(200)

    assert %{"data" => []} = request(runner, :get, human_path, %{}) |> json_response(200)
    assert request(owner, :get, session_path <> "?run=1", %{}) |> json_response(403)

    assert %{"data" => [listed], "next_after" => nil} =
             request(owner, :get, human_path <> "?limit=1", %{}) |> json_response(200)

    assert %{"station_name" => _} = listed
    assert Map.drop(listed, ["station_id", "station_name"]) == waiting
    assert resource(owner, :get, "#{human_path}/#{id}") == listed
    assert resource(runner, :get, "#{requests_path}/#{id}#{query}") == waiting

    report =
      Map.merge(session, %{"status" => "waiting", "waiting_for" => "approval", "turn" => 2})

    assert %{"session" => %{"waiting_for" => "approval", "turn" => 2} = saved} =
             resource(runner, :put, item_path <> "/session", report)

    refute Map.has_key?(saved, "runner_session_id")

    answer_path = "#{human_path}/#{id}/answer"

    assert %{"errors" => %{"action" => ["must be one of: allow_once, reject"]}} =
             request(owner, :put, answer_path, %{"action" => "allow_for_work_item"})
             |> json_response(422)

    answer = %{"action" => "reject"}

    assert %{"state" => "answered", "action" => "reject"} =
             answered = resource(owner, :put, answer_path, answer)

    assert request(owner, :put, answer_path, answer) |> json_response(409)
    assert resource(runner, :get, "#{requests_path}/#{id}#{query}") == answered
    assert resource(runner, :put, "#{requests_path}/#{id}/close", session) == answered

    revision = next_approval_revision(stream)
    assert revision > 0

    reconnect = Req.get!(url, headers: headers, into: :self)
    await_frames(reconnect, initial_state <> frame("approval_changed", %{revision: revision}))

    next_body = Map.put(raise_body, "request_id", Ecto.UUID.generate())
    assert %{"id" => next_id} = resource(runner, :post, requests_path, next_body)

    assert %{"state" => "closed", "close_reason" => "callback_lost"} =
             resource(runner, :put, "#{requests_path}/#{next_id}/close", session)

    closed_revision = next_approval_revision(reconnect)
    assert closed_revision > revision
    assert next_approval_revision(stream) == closed_revision

    assert %{status: 204, resp_body: ""} =
             request(runner, :delete, session_path <> query, %{})

    assert request(runner, :get, "#{requests_path}/#{id}#{query}", %{}) |> json_response(409)

    Req.cancel_async_response(stream)
    Req.cancel_async_response(reconnect)
  end

  defp act(ctx, scope, action, attrs) do
    assert {:ok, _} = Evented.act(scope, ctx.item_id, action, attrs)
    WorkProjections.settle(ctx.projections)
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
