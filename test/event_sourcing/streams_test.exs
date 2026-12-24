defmodule EventSourcing.StreamsTest do
  use EventStoreCase, async: true

  alias EventSourcing.EventData
  alias EventSourcing.Streams

  defp billing do
    {:ok, partition_id} = create_partition("billing")
    [partition_id: partition_id]
  end

  defp inventory do
    {:ok, partition_id} = create_partition("inventory")
    [partition_id: partition_id]
  end

  defp event(n), do: %EventData{event_type: "test.happened", data: %{"n" => n}}
  defp events(range), do: Enum.map(range, &event/1)

  defp append(stream_name, expected, events, opts \\ billing()),
    do: Repo.transaction(Streams.append(stream_name, expected, events, opts))

  defp read(stream_name), do: Streams.read(Repo, stream_name, 0, 1000)

  defp read_partition(partition) do
    {:ok, partition_id} = Streams.partition_id(Repo, partition)
    Streams.read_partition(Repo, partition_id, 0, 1000)
  end

  defp numbers(stream_name) do
    {:ok, events} = read(stream_name)
    Enum.map(events, & &1.data["n"])
  end

  describe "Streams.append/4" do
    test "creates a stream and appends at the expected version" do
      assert {:ok, _} = append("order-1", 0, events(1..2))
      assert {:ok, _} = append("order-1", 2, [event(3)])
      assert numbers("order-1") == [1, 2, 3]
    end

    test "refuses a stale expected version" do
      {:ok, _} = append("order-1", 0, [event(1)])

      assert {:error, _, :wrong_expected_version, _} = append("order-1", 0, [event(2)])
      assert {:error, _, :wrong_expected_version, _} = append("order-1", 2, [event(2)])
      assert {:error, _, :wrong_expected_version, _} = append("order-2", 1, [event(2)])
      assert numbers("order-1") == [1]
    end

    test "gives events dense positions within their partition" do
      {:ok, _} = append("order-1", 0, events(1..2))
      {:ok, _} = append("stock-1", 0, [event(3)], inventory())
      {:ok, _} = append("order-2", 0, [event(4)])

      billing = read_partition("billing")
      assert Enum.map(billing, & &1.event_number) == [1, 2, 3]

      assert Enum.map(billing, &{&1.stream_name, &1.stream_version}) ==
               [{"order-1", 1}, {"order-1", 2}, {"order-2", 1}]

      assert [%{event_number: 1, data: %{"n" => 3}}] = read_partition("inventory")
    end

    test "leaves the shared partition's row alone in the SQL sandbox" do
      opts = billing()
      {:ok, _} = append("order-1", 0, events(1..2), opts)

      assert Streams.partition_version(Repo, opts[:partition_id]) == 0
      assert length(read_partition("billing")) == 2
    end

    test "refuses a partition the test's setup did not create" do
      {:ok, partition_id} = Streams.create_partition(Repo, "unprepared")

      for use_partition <- [
            fn -> append("order-1", 0, [event(1)], partition_id: partition_id) end,
            fn -> Streams.partition_id(Repo, "unprepared") end
          ] do
        assert_raise RuntimeError, ~r/create_partitions\/2 in its setup/, use_partition
      end
    end

    test "keeps a stream in the partition it was created in" do
      {:ok, _} = append("order-1", 0, [event(1)])

      assert {:error, _, :wrong_partition, _} =
               append("order-1", 1, [event(2)], inventory())

      assert numbers("order-1") == [1]

      assert_raise Postgrex.Error, ~r/partition_stream_id is immutable/, fn ->
        Repo.query!(
          "UPDATE event_store_streams SET partition_stream_id = NULL WHERE stream_name = 'order-1'"
        )
      end
    end

    test "returns the event's fields when read" do
      causation_id = Ecto.UUID.generate()

      {:ok, _} =
        append("order-1", 0, [
          %EventData{
            event_type: "order.placed",
            event_version: 2,
            data: %{"total" => 10},
            metadata: %{"actor" => "me"},
            causation_id: causation_id
          }
        ])

      assert {:ok, [recorded]} = read("order-1")
      assert recorded.event_type == "order.placed"
      assert recorded.event_version == 2
      assert recorded.data == %{"total" => 10}
      assert recorded.metadata == %{"actor" => "me"}
      assert recorded.causation_id == causation_id
      assert recorded.correlation_id == nil
      assert %DateTime{} = recorded.created_at
    end

    test "returns the partition's id on every create" do
      assert billing() == billing()
      assert billing() != inventory()
    end

    test "requires a partition and refuses to append to one" do
      assert_raise KeyError, fn -> append("order-1", 0, [event(1)], []) end
      assert_raise ArgumentError, fn -> append("$all:billing", 0, [event(1)]) end
    end
  end

  test "events and memberships cannot be changed" do
    {:ok, _} = append("order-1", 0, [event(1)])

    assert_raise Postgrex.Error, ~r/immutable/, fn ->
      Repo.query!("UPDATE event_store_events SET event_type = 'changed'")
    end

    assert_raise Postgrex.Error, ~r/immutable/, fn ->
      Repo.query!("DELETE FROM event_store_stream_events")
    end
  end
end
