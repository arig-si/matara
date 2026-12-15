defmodule EventSourcing.SkippedEvents do
  @moduledoc false
  import Ecto.Query

  alias Ecto.Multi
  alias EventSourcing.SkippedEvent
  alias EventSourcing.Stream, as: StoredStream
  alias EventSourcing.Streams
  alias EventSourcing.Subscriber
  alias EventSourcing.Subscription

  def list(repo, %Subscriber{} = subscriber),
    do: repo.all(from(skipped in of(subscriber), order_by: skipped.event_number))

  def retry(repo, %Subscriber{} = subscriber, event_number) do
    with {:ok, skipped, partition_id} <- fetch(repo, subscriber, event_number) do
      [event] = Streams.read_partition(repo, partition_id, event_number, 1)

      Multi.new()
      |> Multi.delete(:skipped, skipped)
      |> Multi.run(:handled, fn repo, _changes ->
        Subscriber.handle_event(repo, subscriber, event)
      end)
      |> repo.transaction()
      |> case do
        {:ok, %{handled: changes}} ->
          Subscriber.after_commit(subscriber, [changes])
          :ok

        {:error, _step, reason, _changes} ->
          {:error, reason}
      end
    end
  end

  def discard(repo, %Subscriber{} = subscriber, event_number) do
    case repo.delete_all(
           from(skipped in of(subscriber), where: skipped.event_number == ^event_number)
         ) do
      {1, _} -> :ok
      {0, _} -> {:error, :not_found}
    end
  end

  defp fetch(repo, subscriber, event_number) do
    from(skipped in of(subscriber),
      join: subscription in Subscription,
      on: subscription.id == skipped.subscription_id,
      where: skipped.event_number == ^event_number,
      select: {skipped, subscription.partition_stream_id}
    )
    |> repo.one()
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
