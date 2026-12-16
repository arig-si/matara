defmodule EventSourcing.Aggregate do
  @moduledoc "The initial state, event reducer, and codec for a single stream."

  @enforce_keys [:initial, :apply, :encode, :decode]
  defstruct @enforce_keys

  def replay(aggregate, records, current) do
    Enum.reduce(records, current, fn recorded, {state, _version} ->
      {aggregate.apply.(state, aggregate.decode.(recorded)), recorded.event_number}
    end)
  end

  def execute(aggregate, state, action) do
    with {:ok, events} <- action.(state) do
      next_state = Enum.reduce(events, state, &aggregate.apply.(&2, &1))
      {:ok, events, next_state}
    end
  end
end
