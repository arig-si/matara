defmodule Matara.Execution.MessageStreamTest do
  use Matara.DataCase, async: true

  import Matara.ExecutionFixtures

  alias Matara.Execution.AcpLinks
  alias Matara.Execution.MessageStream
  alias Matara.Execution.RetransmissionBuffer
  alias Matara.Execution.Workbenches
  alias MataraWeb.ScriptedWorkbenchProvider

  setup do
    ctx = setup_execution()
    shutdown_dispatcher(ctx.options)
    id = work_item(ctx.provider)
    wb = Matara.Ids.new_workbench_id()

    {:ok, _} =
      Workbenches.insert(
        id: wb,
        work_item_id: TypeID.from_string!(id),
        provider_id: ctx.provider.id,
        offer: "general",
        state: :ready
      )

    ScriptedWorkbenchProvider.connect!(ctx.port, ctx.token)
    assert_receive {:workbench_provider, _, :connected}

    stream = %MessageStream{
      provider_id: ctx.provider.id,
      workbench_id: to_string(wb),
      link: AcpLinks.insert(wb, id),
      ack_interval: 60_000
    }

    %{stream: stream, wb: wb}
  end

  defp send_lines(stream, lines), do: MessageStream.send_messages(stream, stream.link, lines)

  defp receive_up_to(stream, last) do
    Enum.reduce((stream.link.received + 1)..last, stream, fn seq, stream ->
      {:ok, stream} = MessageStream.accept(stream, seq)
      MessageStream.put_link(stream, stream.link)
    end)
  end

  defp assert_sent(seq, line),
    do:
      assert_receive({:from_matara, "agent/message", %{"seq" => ^seq, "message" => ^line}}, 1_000)

  test "takes the next message, and neither one seen nor one that skips", %{stream: stream} do
    stream = receive_up_to(stream, 4)

    assert {:ok, %{link: %{received: 5}}} = MessageStream.accept(stream, 5)
    assert :duplicate = MessageStream.accept(stream, 4)
    assert :duplicate = MessageStream.accept(stream, 1)
    assert :gap = MessageStream.accept(stream, 7)
  end

  test "numbers lines after the last one sent, saves them and sends them", ctx do
    stream = send_lines(ctx.stream, ["a"])
    stream = send_lines(stream, ["b", "c"])

    assert %{unsaved?: false, link: %{sent: 3}} = stream
    assert %{sent: 3} = AcpLinks.fetch(ctx.wb)
    assert [{1, "a"}, {2, "b"}, {3, "c"}] = RetransmissionBuffer.list(ctx.wb, 0)
    assert_sent(1, "a")
    assert_sent(2, "b")
    assert_sent(3, "c")
  end

  test "saves the number of an arrived message with the link it changed", ctx do
    {:ok, stream} = MessageStream.accept(ctx.stream, 1)
    stream = MessageStream.put_link(stream, %{stream.link | session_id: "s1"})

    assert %{unsaved?: true} = stream
    assert %{received: 0, session_id: nil} = AcpLinks.fetch(ctx.wb)

    assert %{unsaved?: false} = MessageStream.save(stream)
    assert %{received: 1, session_id: "s1"} = AcpLinks.fetch(ctx.wb)
  end

  test "drops the confirmed messages with the next save", ctx do
    stream = ctx.stream |> send_lines(["a", "b"]) |> MessageStream.confirm(1)

    assert %{unsaved?: true} = stream
    assert [{1, "a"}, {2, "b"}] = RetransmissionBuffer.list(ctx.wb, 0)

    stream = MessageStream.save(stream)
    assert [{2, "b"}] = RetransmissionBuffer.list(ctx.wb, 0)

    stream |> MessageStream.confirm(2) |> send_lines(["c"])
    assert [{3, "c"}] = RetransmissionBuffer.list(ctx.wb, 0)
  end

  test "a confirmation never goes back, nor past the last message sent", %{stream: stream} do
    stream = send_lines(stream, ["a", "b", "c"])

    assert %{confirmed: 2} = stream = MessageStream.confirm(stream, 2)
    assert %{confirmed: 2} = MessageStream.confirm(stream, 1)
    assert %{confirmed: 3} = MessageStream.confirm(stream, 9)
  end

  test "acknowledges what was received once, after saving it", ctx do
    stream = receive_up_to(ctx.stream, 2)
    assert_receive :ack_due

    stream = MessageStream.acknowledge(stream)
    assert %{acknowledged: 2, unsaved?: false, ack_timer: nil} = stream
    assert %{received: 2} = AcpLinks.fetch(ctx.wb)
    assert_receive {:from_matara, "messages/ack", %{"lastReceived" => 2}}, 1_000

    assert ^stream = MessageStream.acknowledge(stream)
    refute_receive {:from_matara, "messages/ack", _}
  end

  test "waits before it acknowledges again", %{stream: stream} do
    stream = receive_up_to(stream, 1)
    assert_receive :ack_due

    stream = stream |> MessageStream.acknowledge() |> receive_up_to(2)
    refute_receive :ack_due
    assert Process.read_timer(stream.ack_timer) > 0
  end

  test "sends the messages a provider missed again, and acknowledges to it anew", ctx do
    stream = send_lines(ctx.stream, ["a", "b", "c"])
    stream = stream |> receive_up_to(1) |> MessageStream.acknowledge()
    for {line, seq} <- [{"a", 1}, {"b", 2}, {"c", 3}], do: assert_sent(seq, line)

    assert %{acknowledged: 0, ack_timer: nil} = MessageStream.resend(stream, 1)
    assert_sent(2, "b")
    assert_sent(3, "c")
    refute_received {:from_matara, "agent/message", _}
    assert [{2, "b"}, {3, "c"}] = RetransmissionBuffer.list(ctx.wb, 0)
  end

  test "a reset starts the numbers over in both directions", ctx do
    stream = send_lines(ctx.stream, ["a", "b"])

    stream =
      stream |> receive_up_to(2) |> MessageStream.acknowledge() |> MessageStream.confirm(2)

    stream = MessageStream.reset(stream, %{stream.link | generation: 1})

    assert %{link: %{sent: 0, received: 0, generation: 1}, acknowledged: 0, confirmed: 0} = stream
    assert %{sent: 0, received: 0, generation: 1} = AcpLinks.fetch(ctx.wb)
    assert [] = RetransmissionBuffer.list(ctx.wb, 0)

    assert %{link: %{sent: 1}} = send_lines(stream, ["c"])
    assert [{1, "c"}] = RetransmissionBuffer.list(ctx.wb, 0)
  end
end
