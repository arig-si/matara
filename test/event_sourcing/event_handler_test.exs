defmodule EventSourcing.EventHandlerTest do
  use EventStoreCase, async: true

  import ExUnit.CaptureLog

  alias EventSourcing.EventHandler
  alias EventSourcing.Subscription
  alias EventStoreCase.Counter

  @partition "handler-test"
  @name "count"

  setup %{stream: stream} do
    {:ok, id} = EventStore.create_partition(@partition)
    {:ok, _, _} = Counter.add(stream, [1, 2, 3], partition_id: id)
    :ok
  end

  defp handler(fun) do
    %EventHandler{name: @name, partition: @partition, decode: & &1.data["n"], handle: fun}
  end

  defp start(handler) do
    start_supervised!(EventStore.subscriber_spec(handler, callers: [self()], listen: false))
  end

  defp position, do: Repo.get_by!(Subscription, name: @name).last_seen

  test "acknowledges each success and redelivers a failed command outside the transaction", %{
    stream: stream
  } do
    test = self()
    attempts = start_supervised!({Agent, fn -> 0 end})

    handler =
      handler(fn n ->
        send(test, {:handled, n, position(), Repo.in_transaction?()})

        if n == 2 and Agent.get_and_update(attempts, &{&1, &1 + 1}) == 0,
          do: raise("interrupted after the command"),
          else: :ok
      end)

    capture_log(fn ->
      start(handler)
      assert :ok = EventStore.await_subscriber(handler, stream, 3)
    end)

    assert {:messages,
            [
              {:handled, 1, 0, false},
              {:handled, 2, 1, false},
              {:handled, 2, 1, false},
              {:handled, 3, 2, false}
            ]} = Process.info(self(), :messages)

    assert position() == 3
  end

  test "keeps a skipped event until its handler succeeds on retry", %{stream: stream} do
    handler =
      handler(fn
        2 -> {:error, :refused}
        n -> {:ok, n}
      end)

    handler = %{handler | max_failures: 2}

    capture_log(fn ->
      start(handler)
      assert :ok = EventStore.await_subscriber(handler, stream, 3)
    end)

    assert position() == 3
    assert [%{event_number: 2, failures: 2}] = EventStore.skipped_events(handler)
    assert {:error, :refused} = EventStore.retry_skipped_event(handler, 2)

    retry =
      handler(fn 2 ->
        refute Repo.in_transaction?()
        assert [%{event_number: 2}] = EventStore.skipped_events(handler)
        :ok
      end)

    assert :ok = EventStore.retry_skipped_event(retry, 2)
    assert [] = EventStore.skipped_events(handler)
    assert position() == 3
  end

  test "returns the full command failure on retry and records only the step and reason", %{
    stream: stream
  } do
    failure = {:error, :project, :refused, %{previous: 1}}

    handler =
      handler(fn
        2 -> failure
        n -> {:ok, n}
      end)

    handler = %{handler | max_failures: 1}

    capture_log(fn ->
      start(handler)
      assert :ok = EventStore.await_subscriber(handler, stream, 3)
    end)

    assert [%{event_number: 2, error: "step :project: :refused"}] =
             EventStore.skipped_events(handler)

    assert ^failure = EventStore.retry_skipped_event(handler, 2)
  end

  test "resumes a subscription at its existing checkpoint", %{stream: stream} do
    test = self()

    handler =
      handler(fn n ->
        send(test, {:handled, n})
        :ok
      end)

    start(handler)
    assert :ok = EventStore.await_subscriber(handler, stream, 3)
    stop_supervised!({EventStore, @partition, @name})

    start(handler)
    assert :ok = EventStore.await_subscriber(handler, stream, 3)

    assert {:messages, [{:handled, 1}, {:handled, 2}, {:handled, 3}]} =
             Process.info(self(), :messages)
  end
end
