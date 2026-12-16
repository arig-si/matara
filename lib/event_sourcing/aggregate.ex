defmodule EventSourcing.Aggregate do
  @moduledoc "The initial state, event reducer, and codec for a single stream."

  alias Ecto.Multi
  alias EventSourcing.Streams

  @enforce_keys [:initial, :apply, :encode, :decode]
  defstruct @enforce_keys

  def rebuild(repo, stream_name, %__MODULE__{} = aggregate) do
    repo
    |> Streams.stream(stream_name)
    |> Enum.reduce({aggregate.initial, 0}, fn recorded, {state, _version} ->
      {aggregate.apply.(state, aggregate.decode.(recorded)), recorded.event_number}
    end)
  end

  def execute(repo, stream_name, %__MODULE__{} = aggregate, action, opts) do
    {attempts, opts} = Keyword.pop(opts, :attempts, 1)
    decide(repo, stream_name, aggregate, action, opts, attempts)
  end

  defp decide(repo, stream_name, aggregate, action, opts, attempts_left) do
    case decide_once(repo, stream_name, aggregate, action, opts) do
      {:error, :wrong_expected_version} when attempts_left > 1 ->
        decide(repo, stream_name, aggregate, action, opts, attempts_left - 1)

      result ->
        result
    end
  end

  defp decide_once(repo, stream_name, aggregate, action, opts) do
    {state, version} = rebuild(repo, stream_name, aggregate)

    with {:ok, events} <- action.(state),
         :ok <- commit(repo, stream_name, version, events, aggregate, opts) do
      {:ok, Enum.reduce(events, state, &aggregate.apply.(&2, &1))}
    end
  end

  defp commit(_repo, _stream_name, _version, [], _aggregate, _opts), do: :ok

  defp commit(repo, stream_name, version, events, aggregate, opts) do
    {projections, opts} = Keyword.pop(opts, :projections, [])

    events
    |> Enum.reduce(Multi.new(), fn event, multi ->
      Enum.reduce(projections, multi, & &1.(&2, event))
    end)
    |> Multi.append(
      Streams.append(stream_name, version, Enum.map(events, aggregate.encode), opts)
    )
    |> repo.transaction()
    |> case do
      {:ok, _changes} -> :ok
      {:error, _step, reason, _changes} -> {:error, reason}
    end
  end
end
