defmodule EventSourcing.ProjectionTest do
  use EventStoreCase, async: true

  import ExUnit.CaptureLog

  alias Ecto.Multi
  alias EventSourcing.Projection
  alias EventSourcing.Streams
  alias EventStoreCase.Counter

  defmodule OtherStore do
    @moduledoc false
    use EventSourcing.EventStore, repo: Repo
  end

  @counter "projection-counter-1"
  @other_counter "projection-counter-2"

  setup do
    Repo.query!("""
    CREATE TABLE projection_test_totals (
      stream_name text PRIMARY KEY,
      total bigint NOT NULL,
      events bigint NOT NULL
    )
    """)

    {:ok, partition_id} = EventStore.create_partition("projection-test")
    {:ok, other_id} = EventStore.create_partition("projection-test-other")
    %{opts: [partition_id: partition_id], other_opts: [partition_id: other_id]}
  end

  defp projection_spec(projection, opts \\ []) do
    EventStore.subscriber_spec(projection, Keyword.put(opts, :callers, [self()]))
  end

  defp totals(fail_on \\ nil) do
    %Projection{
      name: "totals",
      partition: "projection-test",
      decode: &decode/1,
      project: fn multi, {:added, counter, n} ->
        multi
        |> Multi.run({:fail, counter}, fn _repo, _changes -> fail(fail_on, n) end)
        |> Multi.insert_all(
          {:totals, counter},
          "projection_test_totals",
          [%{stream_name: counter, total: n, events: 1}],
          on_conflict: [inc: [total: n, events: 1]],
          conflict_target: :stream_name
        )
      end
    }
  end

  defp decode(%{event_type: "counter.added", stream_name: counter, data: %{"n" => n}}),
    do: {:added, counter, n}

  defp fail(nil, _n), do: {:ok, nil}

  defp fail(failures, n) do
    if n == 3 and Agent.get_and_update(failures, &{&1 > 0, max(&1 - 1, 0)}),
      do: raise("cannot add 3"),
      else: {:ok, nil}
  end

  defp rows do
    Repo.query!("SELECT stream_name, total, events FROM projection_test_totals ORDER BY 1").rows
  end

  defp last_seen(name) do
    Repo.one!(from(p in "event_store_subscriptions", where: p.name == ^name, select: p.last_seen))
  end

  test "handles the partition's events in order and waits for an event", %{opts: opts} do
    seen = self()

    projection = %Projection{
      name: "order",
      partition: "projection-test",
      decode: &decode/1,
      project: fn multi, {:added, _counter, n} ->
        send(seen, {:handled, n})
        multi
      end
    }

    {:ok, _} = Counter.add(EventStore, @counter, [1, 2], opts)
    {:ok, _} = Counter.add(EventStore, @other_counter, [3], opts)
    start_supervised!(projection_spec(projection, batch_size: 2))

    assert :ok = EventStore.await_subscriber(projection, @other_counter, 1)

    assert {:messages, [{:handled, 1}, {:handled, 2}, {:handled, 3}]} =
             Process.info(self(), :messages)

    assert last_seen("order") == 3
  end

  test "waits for an event appended after it started", %{opts: opts} do
    projection = totals()
    start_supervised!(projection_spec(projection))

    {:ok, _} = Counter.add(EventStore, @counter, [1, 2], opts)
    assert :ok = EventStore.await_subscriber(projection, @counter, 2)
    assert rows() == [[@counter, 3, 2]]
  end

  test "looks up subscribers only in the store that started them", %{opts: opts} do
    start_supervised!(OtherStore)
    projection = totals()
    start_supervised!(OtherStore.subscriber_spec(projection, callers: [self()]))

    {:ok, _} = Counter.add(EventStore, @counter, [1], opts)
    assert :ok = OtherStore.await_subscriber(projection, @counter, 1)

    assert {:error, :subscriber_not_running} =
             EventStore.await_subscriber(projection, @counter, 1)
  end

  test "follows only its own partition", %{opts: opts, other_opts: other_opts} do
    projection = totals()
    start_supervised!(projection_spec(projection))

    {:ok, _} = Counter.add(EventStore, @counter, [1], other_opts)
    {:ok, _} = Counter.add(EventStore, @other_counter, [2], opts)

    assert {:error, :event_not_found} = EventStore.await_subscriber(projection, @counter, 1)
    assert :ok = EventStore.await_subscriber(projection, @other_counter, 1)
    assert rows() == [[@other_counter, 2, 1]]
  end

  test "continues after a restart from where it stopped", %{opts: opts} do
    projection = totals()
    start_supervised!(projection_spec(projection))
    {:ok, _} = Counter.add(EventStore, @counter, [1, 2], opts)
    :ok = EventStore.await_subscriber(projection, @counter, 2)
    stop_supervised!({EventStore, "projection-test", "totals"})

    {:ok, _} = Counter.add(EventStore, @counter, [3], opts)
    start_supervised!(projection_spec(projection))

    assert :ok = EventStore.await_subscriber(projection, @counter, 3)
    assert rows() == [[@counter, 6, 3]]
    assert last_seen("totals") == 3
  end

  test "rolls a failed batch back and retries it, applying each event once", %{opts: opts} do
    failures = start_supervised!({Agent, fn -> 2 end})
    projection = totals(failures)
    {:ok, _} = Counter.add(EventStore, @counter, [1, 2, 3, 4], opts)

    log =
      capture_log(fn ->
        start_supervised!(projection_spec(projection, batch_size: 4))
        assert :ok = EventStore.await_subscriber(projection, @counter, 4)
      end)

    assert log =~ "Subscriber totals of partition projection-test failed on events 1..4"
    assert log =~ "cannot add 3"
    assert Agent.get(failures, & &1) == 0
    assert rows() == [[@counter, 10, 4]]
  end

  test "skips events another runner already applied", %{opts: opts} do
    projection = totals()
    start_supervised!(projection_spec(projection))
    {:ok, _} = Counter.add(EventStore, @counter, [1], opts)
    :ok = EventStore.await_subscriber(projection, @counter, 1)

    {:ok, _} = Counter.add(EventStore, @counter, [2, 3], opts)
    Repo.query!("UPDATE event_store_subscriptions SET last_seen = 2 WHERE name = 'totals'")

    assert :ok = EventStore.await_subscriber(projection, @counter, 3)
    assert rows() == [[@counter, 4, 2]]
  end

  test "rolls a failed batch back and then handles its events one by one", %{opts: opts} do
    projection = refusing(2)
    {:ok, _} = Counter.add(EventStore, @counter, [1, 2], opts)

    log =
      capture_log(fn ->
        start_supervised!(projection_spec(projection))
        assert :ok = EventStore.await_subscriber(projection, @counter, 1)
        assert {:error, :timeout} = EventStore.await_subscriber(projection, @counter, 2, 300)
        stop_supervised!({EventStore, projection.partition, projection.name})
      end)

    assert log =~
             "failed on events 1..2: step {:event_store, :projection, 2}: {:refuse, :refused}"

    assert log =~ "failed on events 2..2"
    assert rows() == [[@counter, 1, 1]]
    assert last_seen("refusing") == 1
    assert EventStore.skipped_events(projection) == []
  end

  test "skips an event after max_failures and goes on", %{opts: opts} do
    projection = %{refusing(2) | max_failures: 3}
    {:ok, _} = Counter.add(EventStore, @counter, [1, 2, 3], opts)

    log =
      capture_log(fn ->
        start_supervised!(projection_spec(projection))
        assert :ok = EventStore.await_subscriber(projection, @counter, 3)
      end)

    assert log =~ "skipped event 2 after 3 failures: step {:event_store, :projection, 2}"
    assert rows() == [[@counter, 4, 2]]
    assert last_seen("refusing") == 3

    assert [%{event_number: 2, failures: 3, error: error}] =
             EventStore.skipped_events(projection)

    assert error =~ "{:refuse, :refused}"
  end

  test "retries a skipped event and forgets it once it is handled", %{opts: opts} do
    projection = %{refusing(2) | max_failures: 1}
    {:ok, _} = Counter.add(EventStore, @counter, [1, 2], opts)

    capture_log(fn ->
      start_supervised!(projection_spec(projection))
      assert :ok = EventStore.await_subscriber(projection, @counter, 2)
    end)

    assert {:error, {:refuse, :refused}} = EventStore.retry_skipped_event(projection, 2)
    assert [%{event_number: 2}] = EventStore.skipped_events(projection)

    assert :ok = EventStore.retry_skipped_event(%{totals() | name: "refusing"}, 2)
    assert rows() == [[@counter, 3, 2]]
    assert EventStore.skipped_events(projection) == []
    assert {:error, :not_found} = EventStore.retry_skipped_event(projection, 2)
  end

  test "discards a skipped event without handling it", %{opts: opts} do
    projection = %{refusing(1) | max_failures: 1}
    {:ok, _} = Counter.add(EventStore, @counter, [1], opts)

    capture_log(fn ->
      start_supervised!(projection_spec(projection))
      assert :ok = EventStore.await_subscriber(projection, @counter, 1)
    end)

    assert :ok = EventStore.discard_skipped_event(projection, 1)
    assert EventStore.skipped_events(projection) == []
    assert rows() == []
    assert {:error, :not_found} = EventStore.discard_skipped_event(projection, 1)
  end

  test "starts a new subscription after the current events with start_from :current",
       %{opts: opts} do
    {:ok, _} = Counter.add(EventStore, @counter, [1], opts)
    projection = %{totals() | start_from: :current}
    start_supervised!(projection_spec(projection))

    {:ok, _} = Counter.add(EventStore, @counter, [2], opts)
    assert :ok = EventStore.await_subscriber(projection, @counter, 2)
    assert rows() == [[@counter, 2, 1]]
  end

  defp refusing(refused) do
    %{
      totals()
      | name: "refusing",
        project: fn multi, {:added, counter, n} ->
          multi
          |> totals().project.({:added, counter, n})
          |> Multi.run(:refuse, fn _repo, _changes ->
            if n == refused, do: {:error, :refused}, else: {:ok, nil}
          end)
        end
    }
  end

  test "stops when its partition does not exist" do
    missing = %{totals() | partition: "projection-test-missing"}

    assert {:error, {{:partition_not_found, "projection-test-missing"}, _child}} =
             start_supervised(projection_spec(missing))

    assert {:error, :partition_not_found} =
             Streams.partition_id(Repo, "projection-test-missing")
  end

  test "reports a projection that is not running" do
    assert {:error, :subscriber_not_running} =
             EventStore.await_subscriber(totals(), @counter, 1)
  end
end
