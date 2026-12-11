defmodule Matara.EventStore.SkippedEvents do
  @moduledoc false
  import Ecto.Query

  alias Ecto.Multi
  alias Matara.EventStore.SkippedEvent
  alias Matara.EventStore.Stream, as: StoredStream
  alias Matara.EventStore.Streams
  alias Matara.EventStore.Subscriber
  alias Matara.EventStore.Subscription
  alias Matara.Repo

  def list(%Subscriber{} = subscriber),
    do: Repo.all(from(skipped in of(subscriber), order_by: skipped.event_number))

  def retry(%Subscriber{} = subscriber, event_number) do
    with {:ok, skipped, partition_id} <- fetch(subscriber, event_number) do
      [event] = Streams.read_partition(partition_id, event_number, 1)

      Multi.new()
      |> Multi.delete(:skipped, skipped)
      |> Multi.run(:handled, fn repo, _changes ->
        Subscriber.handle_event(repo, subscriber, event)
      end)
      |> Repo.transaction()
      |> case do
        {:ok, %{handled: changes}} ->
          Subscriber.after_commit(subscriber, [changes])
          :ok

        {:error, _step, reason, _changes} ->
          {:error, reason}
      end
    end
  end

  def discard(%Subscriber{} = subscriber, event_number) do
    case Repo.delete_all(
           from(skipped in of(subscriber), where: skipped.event_number == ^event_number)
         ) do
      {1, _} -> :ok
      {0, _} -> {:error, :not_found}
    end
  end

  defp fetch(subscriber, event_number) do
    from(skipped in of(subscriber),
      join: subscription in Subscription,
      on: subscription.id == skipped.subscription_id,
      where: skipped.event_number == ^event_number,
      select: {skipped, subscription.partition_stream_id}
    )
    |> Repo.one()
    |> case do
      {skipped, partition_id} -> {:ok, skipped, partition_id}
      nil -> {:error, :not_found}
    end
  end

  defp of(subscriber) do
    partition = StoredStream.partition_name(subscriber.partition)

    from(skipped in SkippedEvent,
      join: subscription in Subscription,
      on: subscription.id == skipped.subscription_id,
      join: stream in StoredStream,
      on: stream.id == subscription.partition_stream_id,
      where: subscription.name == ^subscriber.name and stream.stream_name == ^partition
    )
  end
end
