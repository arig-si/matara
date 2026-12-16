defmodule EventSourcing.AggregateServerTest do
  use EventStoreCase, async: true

  alias Ecto.Multi
  alias EventSourcing.AggregateServer
  alias EventStoreCase.Counter

  @counter Counter.aggregate()

  setup do
    {:ok, partition_id} = EventStore.create_partition("aggregate-test")
    %{opts: [partition_id: partition_id, stream_type: "counter"]}
  end

  defp start_counter(stream, aggregate \\ @counter) do
    start_supervised!(
      {AggregateServer,
       store: EventStore, stream_name: stream, aggregate: aggregate, callers: [self()]},
      id: make_ref()
    )
  end

  test "serializes concurrent commands", ctx do
    server = start_counter(ctx.stream)

    results =
      1..10
      |> Task.async_stream(fn _ ->
        AggregateServer.execute(server, Counter.add_action([1]), ctx.opts)
      end)
      |> Enum.map(fn {:ok, {:ok, total, _version}} -> total end)

    assert Enum.sort(results) == Enum.to_list(1..10)
    assert {10, 10} = EventStore.rebuild(ctx.stream, @counter)
  end

  test "replays on startup and catches up from the last committed version", ctx do
    test = self()

    counter = %{
      @counter
      | decode: fn recorded ->
          send(test, {:decoded, recorded.event_number})
          Counter.decode(recorded)
        end
    }

    competitor = start_counter(ctx.stream)
    {:ok, 2, 1} = AggregateServer.execute(competitor, Counter.add_action([2]), ctx.opts)

    server = start_counter(ctx.stream, counter)
    assert {:ok, 5, 2} = AggregateServer.execute(server, Counter.add_action([3]), ctx.opts)
    assert_received {:decoded, 1}
    assert {:ok, 9, 3} = AggregateServer.execute(server, Counter.add_action([4]), ctx.opts)
    refute_received {:decoded, _}

    retry_opts = Keyword.put(ctx.opts, :attempts, 2)
    assert {:ok, 14, 4} = AggregateServer.execute(competitor, Counter.add_action([5]), retry_opts)
    assert {:ok, 20, 5} = AggregateServer.execute(server, Counter.add_action([6]), retry_opts)
    assert_received {:decoded, 4}
    refute_received {:decoded, _}
  end

  test "stops when idle", ctx do
    server = start_counter(ctx.stream)
    ref = Process.monitor(server)
    opts = Keyword.put(ctx.opts, :idle_timeout, 50)
    assert {:ok, 3, 1} = AggregateServer.execute(server, Counter.add_action([3]), opts)
    assert_receive {:DOWN, ^ref, :process, ^server, :normal}, 1_000
  end

  test "returns the action's refusal without writing to the stream", ctx do
    server = start_counter(ctx.stream)
    refuse = fn _total -> {:error, {:conflict, "no"}} end

    assert {:error, {:conflict, "no"}} = AggregateServer.execute(server, refuse, ctx.opts)
    assert {0, 0} = EventStore.rebuild(ctx.stream, @counter)
  end

  test "succeeds on the third attempt using the latest state", ctx do
    server = start_counter(ctx.stream)
    competitor = start_counter(ctx.stream)

    racing = fn total ->
      if total < 10,
        do: {:ok, _, _} = AggregateServer.execute(competitor, Counter.add_action([5]), ctx.opts)

      {:ok, [{:added, total + 1}]}
    end

    opts = Keyword.put(ctx.opts, :attempts, 3)
    assert {:ok, 21, 3} = AggregateServer.execute(server, racing, opts)
    assert {21, 3} = EventStore.rebuild(ctx.stream, @counter)
  end

  test "catches up even when all three attempts conflict", ctx do
    server = start_counter(ctx.stream)
    competitor = start_counter(ctx.stream)

    always_racing = fn total ->
      {:ok, _, _} = AggregateServer.execute(competitor, Counter.add_action([1]), ctx.opts)
      {:ok, [{:added, total}]}
    end

    limited = Keyword.put(ctx.opts, :attempts, 3)

    assert {:error, {:event_store, :stream}, :wrong_expected_version, %{}} =
             AggregateServer.execute(server, always_racing, limited)

    assert {3, 3} = EventStore.rebuild(ctx.stream, @counter)
    assert {:ok, 4, 4} = AggregateServer.execute(server, Counter.add_action([1]), ctx.opts)
  end

  describe "execute/3 with projections" do
    setup %{stream: stream, opts: opts} do
      Repo.query!("CREATE TEMPORARY TABLE counter_view (n integer NOT NULL)")
      %{server: start_counter(stream), opts: Keyword.put(opts, :projections, [&project_added/2])}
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

    test "writes each event's projection before the append, in the same transaction", ctx do
      assert {:ok, 3, 2} =
               AggregateServer.execute(ctx.server, Counter.add_action([1, 2]), ctx.opts)

      assert seen() == [1, 2]
      assert {3, 2} = EventStore.rebuild(ctx.stream, @counter)
    end

    test "only the winning command leaves a projection", ctx do
      {:ok, 0, 0} = AggregateServer.execute(ctx.server, Counter.add_action([]), ctx.opts)
      competitor = start_counter(ctx.stream)
      {:ok, 5, 1} = AggregateServer.execute(competitor, Counter.add_action([5]), ctx.opts)

      assert {:error, {:event_store, :stream}, :wrong_expected_version,
              %{{:counter_view, 1} => 1}} =
               AggregateServer.execute(ctx.server, Counter.add_action([1]), ctx.opts)

      assert seen() == [5]
      assert {5, 1} = EventStore.rebuild(ctx.stream, @counter)
    end

    test "returns the failed step and earlier results after rollback", ctx do
      assert {:error, {:counter_view, -1}, :negative, %{{:counter_view, 1} => 1}} =
               AggregateServer.execute(ctx.server, Counter.add_action([1, -1]), ctx.opts)

      assert seen() == []
      assert {0, 0} = EventStore.rebuild(ctx.stream, @counter)
      assert {:ok, 2, 1} = AggregateServer.execute(ctx.server, Counter.add_action([2]), ctx.opts)
      assert seen() == [2]
    end

    test "projects nothing when the action decides no events", ctx do
      assert {:ok, 0, 0} = AggregateServer.execute(ctx.server, Counter.add_action([]), ctx.opts)
      assert seen() == []
      assert {0, 0} = EventStore.rebuild(ctx.stream, @counter)
    end
  end
end
