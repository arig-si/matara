defmodule EventSourcing.EventStoreTest do
  use EventStoreCase, async: true

  alias EventStoreCase.Counter

  test "rebuilds the stored state and version independently of a running aggregate" do
    {:ok, id} = EventStore.create_partition("billing")
    assert {0, 0} = EventStore.rebuild("counter", Counter.aggregate())
    {:ok, 6} = Counter.add(EventStore, "counter", [1, 2, 3], partition_id: id)
    assert {6, 3} = EventStore.rebuild("counter", Counter.aggregate())
  end

  describe "read/3 and stream/3" do
    setup do
      {:ok, id} = EventStore.create_partition("billing")
      {:ok, _} = Counter.add(EventStore, "counter", 1..5, partition_id: id)
      :ok
    end

    test "reads from a version, a count at a time" do
      assert {:ok, events} = EventStore.read("counter", 2, 2)
      assert Enum.map(events, & &1.event_number) == [2, 3]
      assert {:ok, []} = EventStore.read("missing")
    end

    test "streams every event lazily in batches" do
      assert "counter" |> EventStore.stream(0, 2) |> Enum.map(& &1.data["n"]) == [
               1,
               2,
               3,
               4,
               5
             ]

      assert "counter" |> EventStore.stream(4, 2) |> Enum.map(& &1.data["n"]) == [4, 5]
    end
  end
end
