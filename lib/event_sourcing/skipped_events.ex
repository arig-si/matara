defmodule EventSourcing.SkippedEvents do
  @moduledoc false
  import Ecto.Query

  alias Ecto.Multi
  alias EventSourcing.EventHandler
  alias EventSourcing.Projection
  alias EventSourcing.Sandbox
  alias EventSourcing.SkippedEvent
  alias EventSourcing.Stream, as: StoredStream
  alias EventSourcing.Streams
  alias EventSourcing.Subscription

  def list(repo, subscriber),
    do: repo.all(from(skipped in of(repo, subscriber), order_by: skipped.event_number))

  def retry(repo, subscriber, event_number) do
    with {:ok, skipped, partition_id} <- fetch(repo, subscriber, event_number) do
      [event] = Streams.read_partition(repo, partition_id, event_number, 1)

      retry(repo, subscriber, skipped, event)
    end
  end

  defp retry(repo, %EventHandler{} = handler, skipped, event) do
    with :ok <- EventHandler.handle(handler, event) do
      repo.delete!(skipped)
      :ok
    end
  end

  defp retry(repo, %Projection{} = projection, skipped, event) do
    Multi.new()
    |> Multi.delete(:skipped, skipped)
    |> Multi.run(:handled, fn repo, _changes ->
      Projection.project(repo, projection, event)
    end)
    |> repo.transaction()
    |> case do
      {:ok, %{handled: changes}} ->
        Projection.after_commit(projection, [changes])
        :ok

      {:error, _step, reason, _changes} ->
        {:error, reason}
    end
  end

  def discard(repo, subscriber, event_number) do
    case repo.delete_all(
           from(skipped in of(repo, subscriber), where: skipped.event_number == ^event_number)
         ) do
      {1, _} -> :ok
      {0, _} -> {:error, :not_found}
    end
  end

  defp fetch(repo, subscriber, event_number) do
    from(skipped in of(repo, subscriber),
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

  defp of(repo, subscriber) do
    partition =
      repo |> Sandbox.partition(subscriber.partition) |> StoredStream.partition_name()

    from(skipped in SkippedEvent,
      join: subscription in Subscription,
      on: subscription.id == skipped.subscription_id,
      join: stream in StoredStream,
      on: stream.id == subscription.partition_stream_id,
      where: subscription.name == ^subscriber.name and stream.stream_name == ^partition
    )
  end
end
