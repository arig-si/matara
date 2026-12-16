defmodule EventSourcing.ProjectionAfterCommitTest do
  use EventStoreCase, async: true

  import ExUnit.CaptureLog

  alias Ecto.Multi
  alias EventSourcing.EventData
  alias EventSourcing.Projection
  alias EventSourcing.Streams

  setup do
    partition = "after-commit-#{System.unique_integer([:positive])}"
    {:ok, partition_id} = EventStore.create_partition(partition)
    test = self()

    projection = %Projection{
      name: "told",
      partition: partition,
      decode: & &1.data["n"],
      project: fn multi, n ->
        multi
        |> Multi.put(:n, n)
        |> Multi.run(:refuse, fn _repo, _changes ->
          if n == 13 do
            send(test, :refused)
            {:error, :unlucky}
          else
            {:ok, nil}
          end
        end)
      end,
      after_commit: &send(test, {:committed, &1.n})
    }

    %{projection: projection, opts: [partition_id: partition_id]}
  end

  defp append(numbers, opts) do
    events = Enum.map(numbers, &%EventData{event_type: "test.added", data: %{"n" => &1}})
    Streams.append(Repo, "counter", :any, events, opts)
  end

  test "is called with each event's changes, in order, once the batch commits", ctx do
    {:ok, 2} = append([1, 2], ctx.opts)
    start_supervised!(EventStore.subscriber_spec(ctx.projection, callers: [self()]))
    :ok = EventStore.await_subscriber(ctx.projection, "counter", 2)

    assert {:messages, [{:committed, 1}, {:committed, 2}]} = Process.info(self(), :messages)
  end

  test "is not called for a batch that was rolled back", ctx do
    {:ok, 2} = append([1, 13], ctx.opts)

    capture_log(fn ->
      pid = start_supervised!(EventStore.subscriber_spec(ctx.projection, callers: [self()]))
      :sys.get_state(pid)
      assert_received :refused
    end)

    refute_received {:committed, _n}
  end
end
