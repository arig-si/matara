defmodule EventSourcing.StreamsTest do
  use EventStoreCase, async: true

  alias Ecto.Multi
  alias EventSourcing.EventData
  alias EventSourcing.Streams

  defp billing do
    {:ok, partition_id} = Streams.create_partition(Repo, "billing")
    [partition_id: partition_id]
  end

  defp inventory do
    {:ok, partition_id} = Streams.create_partition(Repo, "inventory")
    [partition_id: partition_id]
  end

  defp event(n), do: %EventData{event_type: "test.happened", data: %{"n" => n}}
  defp events(range), do: Enum.map(range, &event/1)

  defp append(stream_name, expected, events, opts \\ billing()),
    do: Streams.append(Repo, stream_name, expected, events, opts)

  defp read(stream_name), do: Streams.read(Repo, stream_name, 0, 1000)

  defp numbers(stream_name) do
    {:ok, events} = read(stream_name)
    Enum.map(events, & &1.data["n"])
  end

  describe "Streams.append/5" do
    test "creates a stream and appends at the expected version" do
      assert {:ok, 2} = append("order-1", :no_stream, events(1..2))
      assert {:ok, 3} = append("order-1", 2, [event(3)])
      assert numbers("order-1") == [1, 2, 3]
    end

    test "refuses a stale expected version" do
      {:ok, 1} = append("order-1", :no_stream, [event(1)])

      assert {:error, :wrong_expected_version} = append("order-1", 0, [event(2)])
      assert {:error, :wrong_expected_version} = append("order-1", 2, [event(2)])
      assert {:error, :wrong_expected_version} = append("order-1", :no_stream, [event(2)])
      assert {:error, :wrong_expected_version} = append("order-2", :stream_exists, [event(2)])
      assert numbers("order-1") == [1]
    end

    test "appends to any stream state with :any" do
      assert {:ok, 1} = append("order-1", :any, [event(1)])
      assert {:ok, 2} = append("order-1", :any, [event(2)])
      assert {:ok, 3} = append("order-1", :stream_exists, [event(3)])
    end

    test "gives events dense positions within their partition" do
      {:ok, _} = append("order-1", :no_stream, events(1..2))
      {:ok, _} = append("stock-1", :no_stream, [event(3)], inventory())
      {:ok, _} = append("order-2", :no_stream, [event(4)])

      {:ok, billing} = read("$all:billing")
      assert Enum.map(billing, & &1.event_number) == [1, 2, 3]

      assert Enum.map(billing, &{&1.stream_name, &1.stream_version}) ==
               [{"order-1", 1}, {"order-1", 2}, {"order-2", 1}]

      assert {:ok, [%{event_number: 1, data: %{"n" => 3}}]} =
               read("$all:inventory")
    end

    test "keeps a stream in the partition it was created in" do
      {:ok, 1} = append("order-1", :no_stream, [event(1)])

      assert {:error, :wrong_partition} =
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

      {:ok, 1} =
        append("order-1", :no_stream, [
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
      assert_raise KeyError, fn -> append("order-1", :any, [event(1)], []) end
      assert_raise ArgumentError, fn -> append("$all:billing", :any, [event(1)]) end
    end
  end

  describe "Streams.append_multi/5" do
    test "commits inline projections with the append" do
      result =
        Multi.new()
        |> Multi.run(:projection, fn repo, _ ->
          {:ok, repo.query!("SELECT 1")}
        end)
        |> Streams.append_multi("order-1", :no_stream, [event(1)], billing())
        |> Repo.transaction()

      assert {:ok, %{{:event_store, "order-1", :stream} => %{version: 1}}} = result
    end

    test "rolls back the projection when the version is stale" do
      {:ok, 1} = append("order-1", :no_stream, [event(1)])

      result =
        Multi.new()
        |> Multi.insert_all(:projection, "event_store_subscriptions", [
          %{name: "projection", partition_stream_id: billing()[:partition_id]}
        ])
        |> Streams.append_multi("order-1", 0, [event(2)], billing())
        |> Repo.transaction()

      assert {:error, {:event_store, "order-1", :stream}, :wrong_expected_version, _} = result

      assert Repo.aggregate(
               from(s in "event_store_subscriptions", where: s.name == "projection"),
               :count
             ) == 0
    end

    test "appends to several streams of one partition in one transaction" do
      assert {:ok, _} =
               Multi.new()
               |> Streams.append_multi("order-1", :no_stream, [event(1)], billing())
               |> Streams.append_multi("order-2", :no_stream, [event(2)], billing())
               |> Repo.transaction()

      assert numbers("$all:billing") == [1, 2]
    end

    test "refuses to append to two partitions in one transaction" do
      result =
        Multi.new()
        |> Streams.append_multi("order-1", :no_stream, [event(1)], billing())
        |> Streams.append_multi("stock-1", :no_stream, [event(2)], inventory())
        |> Repo.transaction()

      assert {:error, {:event_store, "stock-1", :stream}, :cross_partition, _} = result
      assert numbers("order-1") == []
    end
  end

  describe "Streams.link/5" do
    test "links events into another stream without copying them" do
      {:ok, _} = append("order-1", :no_stream, events(1..2))
      {:ok, [first, second]} = read("order-1")

      assert {:ok, 2} =
               Streams.link(Repo, "vip", :no_stream, [second.event_id, first.event_id], billing())

      assert {:ok, [a, b]} = read("vip")
      assert {a.event_number, a.stream_name, a.stream_version} == {1, "order-1", 2}
      assert {b.event_number, b.stream_name, b.stream_version} == {2, "order-1", 1}
      assert a.event_id == second.event_id
      assert numbers("$all:billing") == [1, 2]
    end

    test "refuses unknown and already linked events" do
      {:ok, _} = append("order-1", :no_stream, [event(1)])
      {:ok, [recorded]} = read("order-1")

      assert {:error, :event_not_found} =
               Streams.link(Repo, "vip", :any, [Ecto.UUID.generate()], billing())

      assert {:error, :already_linked} =
               Streams.link(Repo, "order-1", :any, [recorded.event_id], billing())
    end
  end

  describe "Streams.delete_stream/3" do
    test "soft-deletes a stream and keeps its events in its partition" do
      {:ok, 1} = append("order-1", :no_stream, [event(1)])

      assert {:error, :wrong_expected_version} = Streams.delete_stream(Repo, "order-1", 0)
      assert :ok = Streams.delete_stream(Repo, "order-1", 1)
      assert {:ok, []} = read("order-1")
      assert numbers("$all:billing") == [1]
      assert {:error, :wrong_expected_version} = append("order-1", :any, [event(2)])
    end
  end

  test "events and memberships cannot be changed" do
    {:ok, 1} = append("order-1", :no_stream, [event(1)])

    assert_raise Postgrex.Error, ~r/immutable/, fn ->
      Repo.query!("UPDATE event_store_events SET event_type = 'changed'")
    end

    assert_raise Postgrex.Error, ~r/immutable/, fn ->
      Repo.query!("DELETE FROM event_store_stream_events")
    end
  end
end
