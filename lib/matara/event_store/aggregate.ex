defmodule Matara.EventStore.Aggregate do
  @moduledoc """
  Builds an aggregate on a stream. `initial` is its state before any event,
  `apply` folds one event into the state, `encode` turns an event into
  `EventData` and `decode` turns a `RecordedEvent` back into an event.

  `rebuild/2` folds the stream into `{state, version}`. `execute/4` rebuilds,
  calls the action with the state and appends the events it returns at the
  version it read, so a concurrent append returns
  `{:error, :wrong_expected_version}`.
  """

  alias Matara.EventStore.Streams

  @enforce_keys [:initial, :apply, :encode, :decode]
  defstruct @enforce_keys

  def rebuild(stream_name, %__MODULE__{} = aggregate) do
    stream_name
    |> Streams.stream()
    |> Enum.reduce({aggregate.initial, 0}, fn recorded, {state, _version} ->
      {aggregate.apply.(state, aggregate.decode.(recorded)), recorded.event_number}
    end)
  end

  def execute(stream_name, %__MODULE__{} = aggregate, action, opts) do
    {state, version} = rebuild(stream_name, aggregate)

    with {:ok, events} <- action.(state),
         {:ok, _version} <- append(stream_name, version, events, aggregate, opts) do
      {:ok, Enum.reduce(events, state, &aggregate.apply.(&2, &1))}
    end
  end

  defp append(_stream_name, version, [], _aggregate, _opts), do: {:ok, version}

  defp append(stream_name, version, events, aggregate, opts),
    do: Streams.append(stream_name, version, Enum.map(events, aggregate.encode), opts)
end
