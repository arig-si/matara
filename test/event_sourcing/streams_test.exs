defmodule EventSourcing.StreamsTest do
  use EventStoreCase, async: true

  import Ecto.Query

  alias EventSourcing.EventData
  alias EventSourcing.Sandbox
  alias EventSourcing.Stream, as: StoredStream
  alias EventSourcing.Streams

  defp billing do
    :ok = create_partition("billing")
    [partition: "billing"]
  end

  defp inventory do
    :ok = create_partition("inventory")
    [partition: "inventory"]
  end

  defp event(n), do: %EventData{event_type: "test.happened", data: %{"n" => n}}
  defp events(range), do: Enum.map(range, &event/1)

  defp append(stream_name, expected, events, opts \\ billing()),
    do: Repo.transaction(Streams.append(stream_name, expected, events, opts))

  defp read(stream_name), do: Streams.read(Repo, stream_name, 0, 1000)

  defp partition_stream(partition),
    do: StoredStream.partition_name(Sandbox.partition(Repo, partition))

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

      {:ok, billing} = read(partition_stream("billing"))
      assert Enum.map(billing, & &1.event_number) == [1, 2, 3]

      assert Enum.map(billing, &{&1.stream_name, &1.stream_version}) ==
               [{"order-1", 1}, {"order-1", 2}, {"order-2", 1}]

      assert {:ok, [%{event_number: 1, data: %{"n" => 3}}]} =
               read(partition_stream("inventory"))
    end

    test "leaves the shared partition alone in the SQL sandbox" do
      :ok = Streams.create_partition(Repo, "billing")
      {:ok, _} = append("order-1", 0, [event(1)])

      assert {:ok, []} = read("$all:billing")
      assert {:ok, [_event]} = read(partition_stream("billing"))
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

    test "creates a partition once" do
      billing()
      billing()

      assert Repo.aggregate(
               where(StoredStream, stream_name: ^partition_stream("billing")),
               :count
             ) == 1
    end

    test "refuses to create a stream in a partition that does not exist" do
      assert_raise Postgrex.Error, ~r/partition_rows_have_no_partition/, fn ->
        append("order-1", 0, [event(1)], partition: "missing")
      end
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
