defmodule EventSourcing.Subscriber do
  @moduledoc "A named consumer of events from one partition."

  alias Ecto.Multi
  alias EventSourcing.SubscriberServer

  @enforce_keys [:name, :partition, :decode, :handle]
  defstruct @enforce_keys ++ [after_commit: nil, start_from: :origin, max_failures: :infinity]

  def child_spec(store, %__MODULE__{} = subscriber, opts) do
    %{
      id: {store, subscriber.partition, subscriber.name},
      start: {SubscriberServer, :start_link, [store, subscriber, opts]}
    }
  end

  @doc false
  def handle_event(repo, subscriber, event) do
    case Multi.new() |> subscriber.handle.(subscriber.decode.(event)) |> repo.transaction() do
      {:ok, changes} -> {:ok, changes}
      {:error, step, reason, _changes} -> {:error, {step, reason}}
    end
  end

  @doc false
  def after_commit(%__MODULE__{after_commit: nil}, _handled), do: :ok
  def after_commit(%__MODULE__{after_commit: fun}, handled), do: Enum.each(handled, fun)
end
