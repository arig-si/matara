defmodule EventSourcing.AggregateServerTest do
  use Matara.DataCase, async: true

  alias Ecto.Multi
  alias EventSourcing.AggregateServer
  alias EventStoreCase.Counter
  alias Matara.EventStore

  @stream "counter-1"
  @counter Counter.aggregate()

  setup do
    {:ok, partition_id} = EventStore.create_partition("aggregate-test")
    %{opts: [partition_id: partition_id, stream_type: "counter"]}
  end

  defp start_counter(aggregate \\ @counter) do
    start_supervised!(
      {AggregateServer,
       store: EventStore, stream_name: @stream, aggregate: aggregate, callers: [self()]},
      id: make_ref()
    )
  end

  test "serializes concurrent commands", %{opts: opts} do
    server = start_counter()

    results =
      1..10
      |> Task.async_stream(fn _ -> AggregateServer.execute(server, Counter.add([1]), opts) end)
      |> Enum.map(fn {:ok, {:ok, total}} -> total end)

    assert Enum.sort(results) == Enum.to_list(1..10)
    assert {10, 10} = EventStore.rebuild(@stream, @counter)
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

    competitor = start_counter()
    {:ok, 2} = AggregateServer.execute(competitor, Counter.add([2]), opts)

    server = start_counter(counter)
    assert {:ok, 5} = AggregateServer.execute(server, Counter.add([3]), opts)
    assert_received {:decoded, 1}
    assert {:ok, 9} = AggregateServer.execute(server, Counter.add([4]), opts)
    refute_received {:decoded, _}

    retry_opts = Keyword.put(opts, :attempts, 2)
    assert {:ok, 14} = AggregateServer.execute(competitor, Counter.add([5]), retry_opts)
    assert {:ok, 20} = AggregateServer.execute(server, Counter.add([6]), retry_opts)
    assert_received {:decoded, 4}
    refute_received {:decoded, _}
  end

  test "stops when idle", %{opts: opts} do
    server = start_counter()
    ref = Process.monitor(server)
    opts = Keyword.put(opts, :idle_timeout, 50)
    assert {:ok, 3} = AggregateServer.execute(server, Counter.add([3]), opts)
    assert_receive {:DOWN, ^ref, :process, ^server, :normal}, 1_000
  end

  test "returns the action's refusal without writing to the stream", %{opts: opts} do
    server = start_counter()
    refuse = fn _total -> {:error, {:conflict, "no"}} end

    assert {:error, {:conflict, "no"}} = AggregateServer.execute(server, refuse, opts)
    assert {0, 0} = EventStore.rebuild(@stream, @counter)
  end

  test "succeeds on the third attempt using the latest state", %{opts: opts} do
    server = start_counter()
    competitor = start_counter()

    racing = fn total ->
      if total < 10,
        do: {:ok, _} = AggregateServer.execute(competitor, Counter.add([5]), opts)

      {:ok, [{:added, total + 1}]}
    end

    opts = Keyword.put(opts, :attempts, 3)
    assert {:ok, 21} = AggregateServer.execute(server, racing, opts)
    assert {21, 3} = EventStore.rebuild(@stream, @counter)
  end

  test "catches up even when all three attempts conflict", %{opts: opts} do
    server = start_counter()
    competitor = start_counter()

    always_racing = fn total ->
      {:ok, _} = AggregateServer.execute(competitor, Counter.add([1]), opts)
      {:ok, [{:added, total}]}
    end

    limited = Keyword.put(opts, :attempts, 3)

    assert {:error, {:event_store, :stream}, :wrong_expected_version, %{}} =
             AggregateServer.execute(server, always_racing, limited)

    assert {3, 3} = EventStore.rebuild(@stream, @counter)
    assert {:ok, 4} = AggregateServer.execute(server, Counter.add([1]), opts)
  end

  describe "execute/3 with projections" do
    setup %{opts: opts} do
      Repo.query!("CREATE TEMPORARY TABLE counter_view (n integer NOT NULL)")
      %{server: start_counter(), opts: Keyword.put(opts, :projections, [&project_added/2])}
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
         %{server: server, opts: opts} do
      assert {:ok, 3} = AggregateServer.execute(server, Counter.add([1, 2]), opts)
      assert seen() == [1, 2]
      assert {3, 2} = EventStore.rebuild(@stream, @counter)
    end

    test "only the winning command leaves a projection", %{server: server, opts: opts} do
      {:ok, 0} = AggregateServer.execute(server, Counter.add([]), opts)
      competitor = start_counter()
      {:ok, 5} = AggregateServer.execute(competitor, Counter.add([5]), opts)

      assert {:error, {:event_store, :stream}, :wrong_expected_version,
              %{{:counter_view, 1} => 1}} =
               AggregateServer.execute(server, Counter.add([1]), opts)

      assert seen() == [5]
      assert {5, 1} = EventStore.rebuild(@stream, @counter)
    end

    test "returns the failed step and earlier results after rollback", %{
      server: server,
      opts: opts
    } do
      assert {:error, {:counter_view, -1}, :negative, %{{:counter_view, 1} => 1}} =
               AggregateServer.execute(server, Counter.add([1, -1]), opts)

      assert seen() == []
      assert {0, 0} = EventStore.rebuild(@stream, @counter)
      assert {:ok, 2} = AggregateServer.execute(server, Counter.add([2]), opts)
      assert seen() == [2]
    end

    test "projects nothing when the action decides no events", %{server: server, opts: opts} do
      assert {:ok, 0} = AggregateServer.execute(server, Counter.add([]), opts)
      assert seen() == []
      assert {0, 0} = EventStore.rebuild(@stream, @counter)
    end
  end
end
