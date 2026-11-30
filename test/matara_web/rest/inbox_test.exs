defmodule MataraWeb.Rest.InboxTest do
  use Matara.DataCase, async: false

  alias Matara.{Accounts, AcceptanceFixtures, Floors, Inbox, Work}
  alias Matara.Accounts.Scope
  alias Matara.Work.Item

  setup do
    customer = Scope.for_user(AcceptanceFixtures.person(:owner))
    {:ok, floor} = Floors.create_floor(customer, %{"name" => "Inbox fixtures"})
    {:ok, %{data: [group]}} = Floors.list_groups(customer, floor.default_revision_id, %{})

    {:ok, _station} =
      Floors.create_station(customer, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "supplier"
      })

    {:ok, %{root_item_id: item_id}} =
      Work.submit_order(customer, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Read the input",
        "budget_nano" => 1_000_000_000
      })

    {:ok, %{token: runtime_token}} =
      Accounts.issue_runtime_token(customer.user.email)

    {:ok, runtime} = Accounts.authenticate_token(runtime_token)
    {:ok, %{token: token}} = Accounts.mint_runner_token(runtime, item_id)
    {:ok, runner} = Accounts.authenticate_token(token)
    %{customer: customer, runner: runner, item_id: item_id, token: token}
  end

  test "an answer becomes an ordered inbox entry and reading advances History's cursor", ctx do
    %{customer: customer, runner: runner, item_id: id} = ctx
    assert {:ok, question} = Work.ask_question(runner, id, %{"text" => "Which input?"})
    assert Inbox.pending(Repo.get!(Item, id)) == 0
    assert {:ok, _} = Work.answer_question(customer, question.id, %{"answer" => "The brief."})
    assert Inbox.pending(Repo.get!(Item, id)) == 1

    assert {:ok, %{entries: [%{seq: seq, text: text}], pending: 0, text: batch}} =
             Inbox.read_and_mark(runner, id)

    assert text ==
             "Answer to your Question #{question.id}, from #{customer.user.email}:\nThe brief."

    assert batch == "1 new, oldest first:\n\n1. #{text}"
    assert Repo.get!(Item, id).cursor == seq
    assert Inbox.pending(Repo.get!(Item, id)) == 0
    assert {:ok, %{entries: [], text: "Nothing new."}} = Inbox.read_and_mark(runner, id)
  end

  test "wake streams state, a repeated positive count after zero, and cancellation", ctx do
    %{customer: customer, runner: runner, item_id: id, token: token} = ctx
    server = start_supervised!({Bandit, plug: MataraWeb.Endpoint, port: 0, startup_log: false})
    {:ok, {_address, port}} = ThousandIsland.listener_info(server)
    url = "http://127.0.0.1:#{port}/rest/v1/items"
    headers = [authorization: "Bearer #{token}", accept: "text/event-stream"]
    assert Req.get!("#{url}/#{Ecto.UUID.generate()}/wake", headers: headers).status == 404

    stream = Req.get!("#{url}/#{id}/wake", headers: headers, into: :self)
    assert stream.status == 200
    assert ["text/event-stream" <> _] = Req.Response.get_header(stream, "content-type")
    await_frames(stream, frame("state", %{state: "in_handoff"}))

    assert {:ok, _} = Work.act(customer, id, "change_budget", %{"delta_nano" => 1})
    await_frames(stream, frame("inbox", %{pending: 1}))
    assert {:ok, %{pending: 0}} = Inbox.read_and_mark(runner, id)

    for _ <- 1..2 do
      assert {:ok, _} = Work.act(runner, id, "commit", %{"understanding" => "Ready"})
      await_frames(stream, frame("state", %{state: "in_work"}))
      assert {:ok, _} = Work.act(customer, id, "amend", %{"reply" => "Clarified"})

      await_frames(
        stream,
        frame("state", %{state: "in_handoff"}) <> frame("inbox", %{pending: 1})
      )

      assert {:ok, %{pending: 0}} = Inbox.read_and_mark(runner, id)
    end

    assert {:ok, _} = Work.act(customer, id, "cancel", %{})

    terminal = frame("state", %{state: "cancelled"}) <> frame("cancelled", %{state: "cancelled"})
    await_frames(stream, terminal)
    assert next_chunk(stream) == [:done]
    assert Req.get!("#{url}/#{id}/wake", headers: headers).body == terminal
  end

  defp frame(name, data), do: "event: #{name}\ndata: #{JSON.encode!(data)}\n\n"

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
