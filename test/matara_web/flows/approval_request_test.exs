defmodule MataraWeb.Flows.ApprovalRequestTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AcceptanceFixtures
  import MataraWeb.RuntimeApi.WakeStream

  alias Matara.CrossContext
  alias Matara.WorkSubscribers

  setup [:register_and_authorize_runtime, :authorize_runner]

  test "an Approval Request answered in REST reaches the Runner and its wake stream", ctx do
    %{scope: customer, item: item_id, runtime: runtime, runner: runner} = ctx
    {:ok, %{token_id: token_id}} = CrossContext.authenticate_token(runner)
    owner = user_token(customer.user).token
    item_path = "/items/#{item_id}"
    requests_path = "/runner/approval-requests"
    human_path = "/approval-requests"

    WorkSubscribers.run(WorkSubscribers.all())
    {url, headers} = wake_url(runner)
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

    assert %{"state" => "answered", "action" => "reject", "station_name" => _} =
             answered = resource(owner, :put, answer_path, answer)

    answered = Map.drop(answered, ["station_id", "station_name"])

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
end
