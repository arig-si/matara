defmodule EventStoreCase.Counter do
  @moduledoc false

  alias EventSourcing.Aggregate
  alias EventSourcing.EventData
  alias Matara.EventStore

  def aggregate do
    %Aggregate{
      initial: 0,
      apply: &__MODULE__.apply_event/2,
      encode: &__MODULE__.encode/1,
      decode: &__MODULE__.decode/1
    }
  end

  def add(stream, numbers, opts),
    do: EventStore.execute(stream, aggregate(), add_action(numbers), opts)

  def add_action(numbers), do: fn _total -> {:ok, Enum.map(numbers, &{:added, &1})} end

  def apply_event(total, {:added, n}), do: total + n
  def encode({:added, n}), do: %EventData{event_type: "counter.added", data: %{"n" => n}}
  def decode(%{event_type: "counter.added", data: %{"n" => n}}), do: {:added, n}
end
