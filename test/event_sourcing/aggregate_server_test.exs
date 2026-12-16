defmodule EventSourcing.AggregateServerTest do
  use EventStoreCase, async: true

  alias Ecto.Multi
  alias EventStoreCase.Counter

  defmodule OtherStore do
    @moduledoc false
    use EventSourcing.EventStore, repo: Repo
  end

  @counter Counter.aggregate()

  setup do
    start_supervised!(OtherStore)
    {:ok, partition_id} = EventStore.create_partition("aggregate-test")
    %{opts: [partition_id: partition_id, stream_type: "counter"]}
  end

  describe "aggregate processes" do
    test "serializes commands for a stream in one process", %{opts: opts} do
      test = self()

      action = fn total ->
        send(test, {:decided, self(), total})
        {:ok, [{:added, 1}]}
      end

      results =
        1..10
        |> Task.async_stream(fn _ -> EventStore.execute("counter-1", @counter, action, opts) end)
        |> Enum.map(fn {:ok, {:ok, total}} -> total end)

      assert Enum.sort(results) == Enum.to_list(1..10)
      assert_received {:decided, pid, 0}
      refute pid == test
      for n <- 1..9, do: assert_received({:decided, ^pid, ^n})
      assert {10, 10} = EventStore.rebuild("counter-1", @counter)
    end

    test "replays on startup and catches up from the last committed version", %{opts: opts} do
      test = self()

      counter = %{
        @counter
        | decode: fn recorded ->
            send(test, {:decoded, recorded.event_number})
            Counter.decode(recorded)
          end
      }

      {:ok, 2} = Counter.add(OtherStore, "counter-1", [2], opts)

      assert {:ok, 5} =
               EventStore.execute("counter-1", counter, fn _ -> {:ok, [{:added, 3}]} end, opts)

      assert_received {:decoded, 1}

      assert {:ok, 9} =
               EventStore.execute("counter-1", counter, fn _ -> {:ok, [{:added, 4}]} end, opts)

      refute_received {:decoded, _}

      retry_opts = Keyword.put(opts, :attempts, 2)
      assert {:ok, 14} = Counter.add(OtherStore, "counter-1", [5], retry_opts)
      assert {:ok, 20} = Counter.add(EventStore, "counter-1", [6], retry_opts)
      assert_received {:decoded, 4}
      refute_received {:decoded, _}
    end

    test "stops when idle and restores the stream on demand", %{opts: opts} do
      test = self()

      action = fn _ ->
        send(test, {:running, self()})
        {:ok, [{:added, 3}]}
      end

      short_idle = Keyword.put(opts, :idle_timeout, 100)
      assert {:ok, 3} = EventStore.execute("counter-1", @counter, action, short_idle)

      assert_received {:running, pid}
      ref = Process.monitor(pid)
      assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 1_000

      assert {:ok, 6} = EventStore.execute("counter-1", @counter, action, opts)
      assert_received {:running, next}
      refute pid == next
    end
  end

  describe "execute/4" do
    test "returns the action's refusal without writing to the stream", %{opts: opts} do
      refuse = fn _total -> {:error, {:conflict, "no"}} end

      assert {:error, {:conflict, "no"}} =
               EventStore.execute("counter-1", @counter, refuse, opts)

      assert {0, 0} = EventStore.rebuild("counter-1", @counter)
    end

    test "succeeds on the third attempt using the latest state", %{opts: opts} do
      racing = fn total ->
        if total < 10,
          do: {:ok, _} = Counter.add(OtherStore, "counter-1", [5], opts)

        {:ok, [{:added, total + 1}]}
      end

      opts = Keyword.put(opts, :attempts, 3)
      assert {:ok, 21} = EventStore.execute("counter-1", @counter, racing, opts)

      assert {21, 3} = EventStore.rebuild("counter-1", @counter)
    end

    test "catches up even when all three attempts conflict", %{opts: opts} do
      always_racing = fn total ->
        {:ok, _} = Counter.add(OtherStore, "counter-2", [1], opts)
        {:ok, [{:added, total}]}
      end

      limited = Keyword.put(opts, :attempts, 3)

      assert {:error, {:event_store, :stream}, :wrong_expected_version, %{}} =
               EventStore.execute("counter-2", @counter, always_racing, limited)

      assert {3, 3} = EventStore.rebuild("counter-2", @counter)
      assert {:ok, 4} = Counter.add(EventStore, "counter-2", [1], opts)
    end
  end

  describe "execute/4 with projections" do
    setup %{opts: opts} do
      Repo.query!("CREATE TEMPORARY TABLE counter_view (n integer NOT NULL)")
      %{opts: Keyword.put(opts, :projections, [&project_added/2])}
    end

    def project_added(multi, {:added, n}) do
      Multi.run(multi, {:counter_view, n}, fn repo, changes ->
        if Map.has_key?(changes, {:event_store, :stream}),
          do: {:error, :projected_after_append},
          else: insert_seen(repo, n)
      end)
    end

    defp insert_seen(_repo, n) when n < 0, do: {:error, :negative}

    defp insert_seen(repo, n) do
      repo.query!("INSERT INTO counter_view (n) VALUES ($1)", [n])
      {:ok, n}
    end

    defp seen, do: List.flatten(Repo.query!("SELECT n FROM counter_view ORDER BY n").rows)

    test "writes each event's projection before the append, in the same transaction",
         %{opts: opts} do
      assert {:ok, 3} = Counter.add(EventStore, "counter-1", [1, 2], opts)
      assert seen() == [1, 2]
      assert {3, 2} = EventStore.rebuild("counter-1", @counter)
    end

    test "only the winning command leaves a projection", %{opts: opts} do
      {:ok, 0} = Counter.add(EventStore, "counter-1", [], opts)
      {:ok, 5} = Counter.add(OtherStore, "counter-1", [5], opts)

      assert {:error, {:event_store, :stream}, :wrong_expected_version,
              %{{:counter_view, 1} => 1}} =
               Counter.add(EventStore, "counter-1", [1], opts)

      assert seen() == [5]
      assert {5, 1} = EventStore.rebuild("counter-1", @counter)
    end

    test "returns the failed step and earlier results after rollback", %{opts: opts} do
      assert {:error, {:counter_view, -1}, :negative, %{{:counter_view, 1} => 1}} =
               Counter.add(EventStore, "counter-1", [1, -1], opts)

      assert seen() == []
      assert {0, 0} = EventStore.rebuild("counter-1", @counter)
      assert {:ok, 2} = Counter.add(EventStore, "counter-1", [2], opts)
      assert seen() == [2]
    end

    test "projects nothing when the action decides no events", %{opts: opts} do
      assert {:ok, 0} = Counter.add(EventStore, "counter-1", [], opts)
      assert seen() == []
      assert {0, 0} = EventStore.rebuild("counter-1", @counter)
    end
  end
end
