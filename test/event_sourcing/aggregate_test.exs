defmodule EventSourcing.AggregateTest do
  use ExUnit.Case, async: true

  alias EventSourcing.Aggregate
  alias EventSourcing.RecordedEvent
  alias EventStoreCase.Counter

  @counter Counter.aggregate()

  test "executes a command against the current state and applies every event in order" do
    action = fn total -> {:ok, [{:added, total * 10}, {:added, 1}]} end
    assert {:ok, [{:added, 30}, {:added, 1}], 34} = Aggregate.execute(@counter, 3, action)
  end

  test "preserves the current state when the action emits no events" do
    assert {:ok, [], 3} = Aggregate.execute(@counter, 3, fn _ -> {:ok, []} end)
  end

  test "returns the action's refusal" do
    assert {:error, :refused} = Aggregate.execute(@counter, 3, fn _ -> {:error, :refused} end)
  end

  test "replays recorded events from the supplied state and version" do
    records =
      for n <- 3..4 do
        %RecordedEvent{event_number: n, event_type: "counter.added", data: %{"n" => n}}
      end

    assert {10, 4} = Aggregate.replay(@counter, records, {3, 2})
    assert {10, 4} = Aggregate.replay(@counter, [], {10, 4})
  end
end
