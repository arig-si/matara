defmodule Matara.EventStoreTest do
  use Matara.DataCase, async: false

  alias Ecto.Multi
  alias Matara.EventStore
  alias Matara.EventStore.EventData

  defp billing do
    {:ok, partition_id} = EventStore.create_partition("billing")
    [partition_id: partition_id]
  end

  defp inventory do
    {:ok, partition_id} = EventStore.create_partition("inventory")
    [partition_id: partition_id]
  end

  defp event(n), do: %EventData{event_type: "test.happened", data: %{"n" => n}}
  defp events(range), do: Enum.map(range, &event/1)

  defp append(stream_name, expected, events, opts \\ billing()),
    do: EventStore.append(stream_name, expected, events, opts)

  defp numbers(stream_name) do
    {:ok, events} = EventStore.read(stream_name)
    Enum.map(events, & &1.data["n"])
  end

  describe "append/4" do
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

      {:ok, billing} = EventStore.read("$all:billing")
      assert Enum.map(billing, & &1.event_number) == [1, 2, 3]

      assert Enum.map(billing, &{&1.stream_name, &1.stream_version}) ==
               [{"order-1", 1}, {"order-1", 2}, {"order-2", 1}]

      assert {:ok, [%{event_number: 1, data: %{"n" => 3}}]} =
               EventStore.read("$all:inventory")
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

      assert {:ok, [recorded]} = EventStore.read("order-1")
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

  describe "append_multi/5" do
    test "commits inline projections with the append" do
      result =
        Multi.new()
        |> Multi.run(:projection, fn repo, _ ->
          {:ok, repo.query!("SELECT 1")}
        end)
        |> EventStore.append_multi("order-1", :no_stream, [event(1)], billing())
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
        |> EventStore.append_multi("order-1", 0, [event(2)], billing())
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
               |> EventStore.append_multi("order-1", :no_stream, [event(1)], billing())
               |> EventStore.append_multi("order-2", :no_stream, [event(2)], billing())
               |> Repo.transaction()

      assert numbers("$all:billing") == [1, 2]
    end

    test "refuses to append to two partitions in one transaction" do
      result =
        Multi.new()
        |> EventStore.append_multi("order-1", :no_stream, [event(1)], billing())
        |> EventStore.append_multi("stock-1", :no_stream, [event(2)], inventory())
        |> Repo.transaction()

      assert {:error, {:event_store, "stock-1", :stream}, :cross_partition, _} = result
      assert numbers("order-1") == []
    end
  end

  describe "link/4" do
    test "links events into another stream without copying them" do
      {:ok, _} = append("order-1", :no_stream, events(1..2))
      {:ok, [first, second]} = EventStore.read("order-1")

      assert {:ok, 2} =
               EventStore.link("vip", :no_stream, [second.event_id, first.event_id], billing())

      assert {:ok, [a, b]} = EventStore.read("vip")
      assert {a.event_number, a.stream_name, a.stream_version} == {1, "order-1", 2}
      assert {b.event_number, b.stream_name, b.stream_version} == {2, "order-1", 1}
      assert a.event_id == second.event_id
      assert numbers("$all:billing") == [1, 2]
    end

    test "refuses unknown and already linked events" do
      {:ok, _} = append("order-1", :no_stream, [event(1)])
      {:ok, [recorded]} = EventStore.read("order-1")

      assert {:error, :event_not_found} =
               EventStore.link("vip", :any, [Ecto.UUID.generate()], billing())

      assert {:error, :already_linked} =
               EventStore.link("order-1", :any, [recorded.event_id], billing())
    end
  end

  describe "read/3 and stream/3" do
    test "reads from a version, a count at a time" do
      {:ok, _} = append("order-1", :no_stream, events(1..5))

      assert {:ok, events} = EventStore.read("order-1", 2, 2)
      assert Enum.map(events, & &1.event_number) == [2, 3]
      assert {:ok, []} = EventStore.read("missing")
    end

    test "streams every event lazily in batches" do
      {:ok, _} = append("order-1", :no_stream, events(1..5))

      assert "order-1" |> EventStore.stream(0, 2) |> Enum.map(& &1.data["n"]) == [1, 2, 3, 4, 5]
      assert "order-1" |> EventStore.stream(4, 2) |> Enum.map(& &1.data["n"]) == [4, 5]
    end
  end

  describe "delete_stream/2" do
    test "soft-deletes a stream and keeps its events in its partition" do
      {:ok, 1} = append("order-1", :no_stream, [event(1)])

      assert {:error, :wrong_expected_version} = EventStore.delete_stream("order-1", 0)
      assert :ok = EventStore.delete_stream("order-1", 1)
      assert {:ok, []} = EventStore.read("order-1")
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

  describe "subscribe/3" do
    setup do
      supervisor = Matara.EventStore.Subscriptions.supervisor()

      on_exit(fn ->
        for {_, pid, _, _} <- DynamicSupervisor.which_children(supervisor),
            do: DynamicSupervisor.terminate_child(supervisor, pid)
      end)

      [billing_id: billing()[:partition_id], inventory_id: inventory()[:partition_id]]
    end

    test "delivers a partition's events and resumes from the last ack", %{billing_id: billing_id} do
      {:ok, _} = append("order-1", :no_stream, events(1..2))
      {:ok, _} = append("stock-1", :no_stream, [event(3)], inventory())
      {:ok, _} = append("order-2", :no_stream, [event(4)])

      {:ok, pid} = EventStore.subscribe("mailer", billing_id, batch_size: 2, poll_interval: 10)
      assert_receive {:events, [%{event_number: 1}, %{event_number: 2}]}
      refute_receive {:events, _}, 50

      assert :ok = EventStore.ack("mailer", billing_id, 2)
      assert_receive {:events, [%{event_number: 3, data: %{"n" => 4}}]}

      {:ok, _} = append("order-2", 1, [event(5)])
      refute_receive {:events, _}, 50
      assert :ok = EventStore.ack("mailer", billing_id, 3)
      assert_receive {:events, [%{event_number: 4, data: %{"n" => 5}}]}

      GenServer.stop(pid)
      {:ok, _} = EventStore.subscribe("mailer", billing_id, poll_interval: 10)
      assert_receive {:events, [%{event_number: 4}]}
    end

    test "follows one stream of the partition", %{billing_id: billing_id} do
      {:ok, _} = append("order-1", :no_stream, [event(1)])
      {:ok, _} = append("order-2", :no_stream, [event(2)])

      {:ok, _} =
        EventStore.subscribe("watcher", billing_id, stream: "order-2", poll_interval: 10)

      assert_receive {:events, [%{stream_name: "order-2", event_number: 1}]}
      refute_receive {:events, _}, 50
    end

    test "only follows a stream of its own partition", %{inventory_id: inventory_id} do
      {:ok, _} = append("order-1", :no_stream, [event(1)])

      {:ok, _} =
        EventStore.subscribe("watcher", inventory_id, stream: "order-1", poll_interval: 10)

      refute_receive {:events, _}, 50
    end

    test "keeps a subscription on the stream it was created for", %{billing_id: billing_id} do
      {:ok, pid} = EventStore.subscribe("watcher", billing_id, stream: "order-1")
      GenServer.stop(pid)

      assert {:error, :subscribed_to_another_stream} =
               EventStore.subscribe("watcher", billing_id, stream: "order-2")
    end

    test "names subscriptions within their partition", %{
      billing_id: billing_id,
      inventory_id: inventory_id
    } do
      {:ok, _} = EventStore.subscribe("mailer", billing_id, poll_interval: 10)
      {:ok, _} = EventStore.subscribe("mailer", inventory_id, poll_interval: 10)

      assert {:error, :subscription_already_exists} =
               EventStore.subscribe("mailer", billing_id)

      assert :ok = EventStore.ack("mailer", inventory_id, 1)
      assert {:error, :subscription_not_found} = EventStore.ack("other", billing_id, 1)
    end

    test "stops when the subscriber exits", %{billing_id: billing_id} do
      parent = self()

      subscriber =
        spawn(fn ->
          {:ok, pid} = EventStore.subscribe("mailer", billing_id, poll_interval: 10)
          send(parent, {:subscribed, pid})
          receive do: (:stop -> :ok)
        end)

      assert_receive {:subscribed, pid}
      ref = Process.monitor(pid)
      send(subscriber, :stop)
      assert_receive {:DOWN, ^ref, :process, ^pid, :normal}
    end
  end
end
