defmodule EventSourcing.Streams do
  @moduledoc false
  import Ecto.Query

  alias Ecto.Multi
  alias EventSourcing.Event
  alias EventSourcing.EventData
  alias EventSourcing.RecordedEvent
  alias EventSourcing.Sandbox
  alias EventSourcing.Stream, as: StoredStream
  alias EventSourcing.StreamEvent

  @channel "event_store"

  def channel, do: @channel

  def create_partition(repo, partition) do
    repo.insert_all(StoredStream, [%{stream_name: StoredStream.partition_name(partition)}],
      on_conflict: :nothing,
      conflict_target: :stream_name
    )

    :ok
  end

  def partition_id(repo, partition) do
    case repo.one(partition_id_query(Sandbox.partition(repo, partition))) do
      nil -> {:error, :partition_not_found}
      id -> {:ok, id}
    end
  end

  def append(stream_name, expected, [_ | _] = events, opts)
      when is_binary(stream_name) and is_integer(expected) and expected >= 0 do
    if StoredStream.partition_name?(stream_name),
      do: raise(ArgumentError, "#{stream_name} is a partition, written by the store")

    partition = Keyword.fetch!(opts, :partition)
    count = length(events)
    rows = Enum.map(events, &event_row/1)
    ids = Enum.map(rows, & &1.id)

    Multi.new()
    |> Multi.run({:event_store, :partition_name}, fn repo, _changes ->
      {:ok, Sandbox.partition(repo, partition)}
    end)
    |> Multi.run({:event_store, :stream}, fn repo, changes ->
      partition = changes[{:event_store, :partition_name}]
      reserve_versions(repo, stream_name, expected, count, partition, opts[:stream_type])
    end)
    |> Multi.insert_all({:event_store, :events}, Event, rows)
    |> Multi.insert_all({:event_store, :memberships}, StreamEvent, fn changes ->
      memberships(ids, changes[{:event_store, :stream}].id, expected + 1)
    end)
    |> Multi.run({:event_store, :partition}, fn repo, changes ->
      partition = changes[{:event_store, :partition_name}]
      add_to_partition(repo, partition, ids, changes[{:event_store, :stream}].id, expected + 1)
    end)
  end

  def read(repo, stream_name, from_version, count) do
    {:ok,
     read_where(
       repo,
       dynamic([_membership, stream], stream.stream_name == ^stream_name),
       from_version,
       count
     )}
  end

  def read_partition(repo, partition_id, from_version, count),
    do:
      read_where(
        repo,
        dynamic([membership], membership.stream_id == ^partition_id),
        from_version,
        count
      )

  def partition_version(repo, partition_id),
    do:
      repo.one!(
        from(stream in StoredStream,
          where: stream.id == ^partition_id,
          select: stream.stream_version
        )
      )

  def partition_position(repo, partition_id, stream_name, stream_version) do
    repo.one(
      from(membership in StreamEvent,
        join: original in StoredStream,
        on: original.id == membership.original_stream_id,
        where:
          membership.stream_id == ^partition_id and original.stream_name == ^stream_name and
            membership.original_stream_version == ^stream_version,
        select: membership.stream_version
      )
    )
  end

  defp partition_id_query(partition) do
    stream_name = StoredStream.partition_name(partition)
    from(stream in StoredStream, where: stream.stream_name == ^stream_name, select: stream.id)
  end

  defp read_where(repo, stream_filter, from_version, count) do
    repo.all(
      from([membership] in recorded_events(),
        where: ^stream_filter,
        where: membership.stream_version >= ^from_version,
        order_by: membership.stream_version,
        limit: ^count
      )
    )
  end

  def stream(repo, stream_name, from_version \\ 0, batch_size \\ 1000) do
    Stream.resource(
      fn -> from_version end,
      fn
        :done ->
          {:halt, :done}

        version ->
          case read(repo, stream_name, version, batch_size) do
            {:ok, []} -> {:halt, version}
            {:ok, events} when length(events) < batch_size -> {events, :done}
            {:ok, events} -> {events, List.last(events).event_number + 1}
          end
      end,
      fn _ -> :ok end
    )
  end

  defp event_row(%EventData{} = event) do
    %{
      id: Ecto.UUID.generate(version: 7),
      event_type: event.event_type,
      event_version: event.event_version,
      data: event.data,
      metadata: event.metadata,
      causation_id: event.causation_id,
      correlation_id: event.correlation_id
    }
  end

  defp memberships(ids, stream_id, first_version) do
    ids
    |> Enum.with_index(first_version)
    |> Enum.map(fn {id, version} ->
      %{
        event_id: id,
        stream_id: stream_id,
        stream_version: version,
        original_stream_id: stream_id,
        original_stream_version: version
      }
    end)
  end

  defp reserve_versions(repo, stream_name, 0, count, partition, stream_type) do
    row = %{
      stream_name: stream_name,
      stream_type: stream_type,
      stream_version: count,
      partition_stream_id: partition_id_query(partition)
    }

    case repo.insert_all(StoredStream, [row],
           on_conflict: :nothing,
           conflict_target: :stream_name,
           returning: [:id]
         ) do
      {1, [stream]} -> {:ok, stream}
      {0, []} -> {:error, :wrong_expected_version}
    end
  end

  defp reserve_versions(repo, stream_name, expected, count, partition, _stream_type) do
    partition_stream_name = StoredStream.partition_name(partition)

    query =
      from(stream in StoredStream,
        join: partition_stream in StoredStream,
        on: partition_stream.id == stream.partition_stream_id,
        where: stream.stream_name == ^stream_name and stream.stream_version == ^expected,
        where: is_nil(stream.deleted_at),
        select: {partition_stream.stream_name, stream}
      )

    case repo.update_all(query, inc: [stream_version: count]) do
      {1, [{^partition_stream_name, stream}]} -> {:ok, stream}
      {1, [_other]} -> {:error, :wrong_partition}
      {0, []} -> {:error, :wrong_expected_version}
    end
  end

  defp add_to_partition(repo, partition, ids, original_stream_id, first_original_version) do
    %{rows: [[position, _notified]]} =
      repo.query!(
        """
        WITH reserved AS (
          UPDATE event_store_streams SET stream_version = stream_version + $1
          WHERE stream_name = $5
          RETURNING id, stream_version
        ), linked AS (
          INSERT INTO event_store_stream_events
            (event_id, stream_id, stream_version, original_stream_id, original_stream_version)
          SELECT event.id, reserved.id, reserved.stream_version - $1 + event.n, $3, $4 + event.n - 1
          FROM reserved, unnest($2::uuid[]) WITH ORDINALITY AS event(id, n)
        )
        SELECT stream_version, pg_notify('#{@channel}', stream_version::text) FROM reserved
        """,
        [
          length(ids),
          Enum.map(ids, &Ecto.UUID.dump!/1),
          original_stream_id,
          first_original_version,
          StoredStream.partition_name(partition)
        ]
      )

    {:ok, position}
  end

  defp recorded_events do
    from(membership in StreamEvent,
      join: stream in StoredStream,
      on: stream.id == membership.stream_id and is_nil(stream.deleted_at),
      join: event in Event,
      on: event.id == membership.event_id,
      join: original in StoredStream,
      on: original.id == membership.original_stream_id,
      select: %RecordedEvent{
        event_id: event.id,
        event_number: membership.stream_version,
        event_type: event.event_type,
        event_version: event.event_version,
        data: event.data,
        metadata: event.metadata,
        stream_name: original.stream_name,
        stream_version: membership.original_stream_version,
        causation_id: event.causation_id,
        correlation_id: event.correlation_id,
        created_at: event.created_at
      }
    )
  end
end
