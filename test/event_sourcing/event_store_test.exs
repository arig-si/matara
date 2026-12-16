defmodule EventSourcing.EventStoreTest do
  use EventStoreCase, async: true

  alias EventStoreCase.Counter

  setup do
    {:ok, id} = EventStore.create_partition("billing")
    %{opts: [partition_id: id]}
  end

  test "reuses the stream process and restores its state after it stops", ctx do
    test = self()

    action = fn _ ->
      send(test, {:running, self()})
      {:ok, [{:added, 3}]}
    end

    assert {:ok, 3, 1} = EventStore.execute(ctx.stream, Counter.aggregate(), action, ctx.opts)
    assert_received {:running, pid}
    refute pid == self()
    assert {:ok, 6, 2} = EventStore.execute(ctx.stream, Counter.aggregate(), action, ctx.opts)
    assert_received {:running, ^pid}

    GenServer.stop(pid)

    assert {:ok, 9, 3} = EventStore.execute(ctx.stream, Counter.aggregate(), action, ctx.opts)
    assert_received {:running, next}
    refute pid == next
  end

  test "rebuilds the stored state and version independently of a running aggregate", ctx do
    assert {0, 0} = EventStore.rebuild(ctx.stream, Counter.aggregate())
    assert {:ok, 6, 3} = Counter.add(ctx.stream, [1, 2, 3], ctx.opts)
    assert {:ok, 6, 3} = Counter.add(ctx.stream, [], ctx.opts)
    assert {6, 3} = EventStore.rebuild(ctx.stream, Counter.aggregate())
  end

  describe "read/3 and stream/3" do
    setup %{stream: stream, opts: opts} do
      {:ok, _, _} = Counter.add(stream, 1..5, opts)
      :ok
    end

    test "reads from a version, a count at a time", %{stream: stream} do
      assert {:ok, events} = EventStore.read(stream, 2, 2)
      assert Enum.map(events, & &1.event_number) == [2, 3]
      assert {:ok, []} = EventStore.read("missing")
    end

    test "streams every event lazily in batches", %{stream: stream} do
      assert stream |> EventStore.stream(0, 2) |> Enum.map(& &1.data["n"]) == [
               1,
               2,
               3,
               4,
               5
             ]

      assert stream |> EventStore.stream(4, 2) |> Enum.map(& &1.data["n"]) == [4, 5]
    end
  end
end
