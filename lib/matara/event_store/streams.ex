defmodule Matara.EventStore.Streams do
  import Ecto.Query

  alias Ecto.Multi
  alias Matara.EventStore.{Event, EventData, RecordedEvent, StreamEvent}
  alias Matara.EventStore.Stream, as: StoredStream
  alias Matara.Repo

  @channel "event_store"

  def channel, do: @channel

  def create_partition(partition) do
    Repo.insert_all(StoredStream, [%{stream_name: StoredStream.partition_name(partition)}],
      on_conflict: :nothing,
      conflict_target: :stream_name
    )

    :ok
  end

  def append(stream_name, expected, events, opts) do
    with_partition(opts, fn ->
      Multi.new()
      |> append_multi(stream_name, expected, events, opts)
      |> Repo.transaction()
      |> case do
        {:ok, changes} -> {:ok, changes[{:event_store, stream_name, :stream}].version}
        {:error, _step, reason, _changes} -> {:error, reason}
      end
    end)
  end

  def append_multi(multi, stream_name, expected, events, opts)
      when is_binary(stream_name) and is_list(events) and events != [] do
    refuse_partition!(stream_name)
    partition_name = opts |> Keyword.fetch!(:partition) |> StoredStream.partition_name()
    count = length(events)
    rows = Enum.map(events, &event_row/1)
    ids = Enum.map(rows, & &1.id)

    multi
    |> Multi.run({:event_store, stream_name, :stream}, fn repo, changes ->
      if other_partition?(changes, partition_name),
        do: {:error, :cross_partition},
        else:
          reserve_versions(repo, stream_name, expected, count, partition_name, opts[:stream_type])
    end)
    |> Multi.run({:event_store, stream_name, :events}, fn repo, changes ->
      %{id: stream_id, version: version} = changes[{:event_store, stream_name, :stream}]
      repo.insert_all(Event, rows)
      repo.insert_all(StreamEvent, memberships(ids, stream_id, version - count + 1, stream_id))
      {:ok, ids}
    end)
    |> Multi.run({:event_store, stream_name, :partition}, fn repo, changes ->
      stream = changes[{:event_store, stream_name, :stream}]
      add_to_partition(repo, stream.partition_id, ids, stream.id, stream.version - count + 1)
    end)
  end

  def link(stream_name, expected, event_ids, opts)
      when is_binary(stream_name) and is_list(event_ids) and event_ids != [] do
    refuse_partition!(stream_name)
    partition_name = opts |> Keyword.fetch!(:partition) |> StoredStream.partition_name()
    count = length(event_ids)

    with_partition(opts, fn ->
      Multi.new()
      |> Multi.run(:stream, fn repo, _changes ->
        reserve_versions(repo, stream_name, expected, count, partition_name, opts[:stream_type])
      end)
      |> Multi.run(:originals, fn repo, _changes -> originals(repo, event_ids) end)
      |> Multi.run(:link, fn repo, %{stream: stream, originals: originals} ->
        insert_links(repo, event_ids, originals, stream.id, stream.version - count + 1)
      end)
      |> Repo.transaction()
      |> case do
        {:ok, %{stream: stream}} -> {:ok, stream.version}
        {:error, _step, reason, _changes} -> {:error, reason}
      end
    end)
  end

  defp with_partition(opts, transaction) do
    case transaction.() do
      {:error, :partition_not_found} ->
        opts |> Keyword.fetch!(:partition) |> create_partition()
        transaction.()

      result ->
        result
    end
  end

  def read(stream_name, from_version \\ 0, count \\ 1000) do
    events =
      from([membership, stream] in recorded_events(),
        where: stream.stream_name == ^stream_name and membership.stream_version >= ^from_version,
        order_by: membership.stream_version,
        limit: ^count
      )
      |> Repo.all()

    {:ok, events}
  end

  def stream(stream_name, from_version \\ 0, batch_size \\ 1000) do
    Stream.resource(
      fn -> from_version end,
      fn
        :done ->
          {:halt, :done}

        version ->
          case read(stream_name, version, batch_size) do
            {:ok, []} -> {:halt, version}
            {:ok, events} when length(events) < batch_size -> {events, :done}
            {:ok, events} -> {events, List.last(events).event_number + 1}
          end
      end,
      fn _ -> :ok end
    )
  end

  def delete_stream(stream_name, expected) when is_binary(stream_name) do
    refuse_partition!(stream_name)

    query =
      from(stream in StoredStream,
        where: stream.stream_name == ^stream_name and is_nil(stream.deleted_at)
      )
      |> where_version(expected)

    case Repo.update_all(query, set: [deleted_at: DateTime.utc_now(:microsecond)]) do
      {1, _} -> :ok
      {0, _} -> {:error, :wrong_expected_version}
    end
  end

  defp where_version(query, expected) when is_integer(expected) and expected >= 0,
    do: where(query, [stream], stream.stream_version == ^expected)

  defp where_version(query, expected) when expected in [:any, :stream_exists], do: query

  defp refuse_partition!(stream_name) do
    if StoredStream.partition_name?(stream_name),
      do: raise(ArgumentError, "#{stream_name} is a partition, written by the store")
  end

  defp other_partition?(changes, partition_name) do
    Enum.any?(changes, fn
      {{:event_store, _stream_name, :stream}, stream} -> stream.partition_name != partition_name
      _change -> false
    end)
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

  defp memberships(ids, stream_id, first_version, original_stream_id) do
    ids
    |> Enum.with_index(first_version)
    |> Enum.map(fn {id, version} ->
      %{
        event_id: id,
        stream_id: stream_id,
        stream_version: version,
        original_stream_id: original_stream_id,
        original_stream_version: version
      }
    end)
  end

  defp reserve_versions(repo, stream_name, expected, count, partition_name, stream_type) do
    case partition_id(repo, partition_name) do
      nil ->
        {:error, :partition_not_found}

      partition_id ->
        reserve_versions(
          repo,
          stream_name,
          expected,
          count,
          partition_name,
          partition_id,
          stream_type
        )
    end
  end

  defp reserve_versions(
         repo,
         stream_name,
         expected,
         count,
         partition_name,
         partition_id,
         stream_type
       ) do
    case update_versions(repo, expected, stream_name, count, partition_id, stream_type) do
      [%{partition_stream_id: ^partition_id} = stream] ->
        {:ok,
         %{
           id: stream.id,
           version: stream.stream_version,
           partition_id: partition_id,
           partition_name: partition_name
         }}

      [_stream] ->
        {:error, :wrong_partition}

      [] ->
        {:error, :wrong_expected_version}
    end
  end

  defp update_versions(repo, expected, stream_name, count, partition_id, stream_type)
       when expected in [:no_stream, 0, :any] do
    row = %{
      stream_name: stream_name,
      stream_type: stream_type,
      stream_version: count,
      partition_stream_id: partition_id
    }

    {_count, streams} =
      repo.insert_all(StoredStream, [row],
        on_conflict: on_conflict(expected, count),
        conflict_target: :stream_name,
        returning: [:id, :stream_version, :partition_stream_id]
      )

    streams
  end

  defp update_versions(repo, expected, stream_name, count, _partition_id, _stream_type) do
    {_count, streams} =
      from(stream in StoredStream,
        where: stream.stream_name == ^stream_name and is_nil(stream.deleted_at),
        select: stream
      )
      |> where_version(expected)
      |> repo.update_all(inc: [stream_version: count])

    streams
  end

  defp on_conflict(:no_stream, _count), do: :nothing

  defp on_conflict(expected, count) do
    from(stream in StoredStream,
      where: is_nil(stream.deleted_at),
      update: [inc: [stream_version: ^count]]
    )
    |> where_version(expected)
  end

  defp partition_id(repo, partition_name) do
    from(stream in StoredStream, where: stream.stream_name == ^partition_name, select: stream.id)
    |> repo.one()
  end

  defp add_to_partition(repo, partition_id, ids, original_stream_id, first_original_version) do
    %{rows: [[position, _notified]]} =
      repo.query!(
        """
        WITH reserved AS (
          UPDATE event_store_streams SET stream_version = stream_version + $1
          WHERE id = $5
          RETURNING stream_version
        ), linked AS (
          INSERT INTO event_store_stream_events
            (event_id, stream_id, stream_version, original_stream_id, original_stream_version)
          SELECT event.id, $5, reserved.stream_version - $1 + event.n, $3, $4 + event.n - 1
          FROM reserved, unnest($2::uuid[]) WITH ORDINALITY AS event(id, n)
        )
        SELECT stream_version, pg_notify('#{@channel}', stream_version::text) FROM reserved
        """,
        [
          length(ids),
          Enum.map(ids, &Ecto.UUID.dump!/1),
          original_stream_id,
          first_original_version,
          partition_id
        ]
      )

    {:ok, position}
  end

  defp originals(repo, event_ids) do
    originals =
      from(membership in StreamEvent,
        where:
          membership.event_id in ^event_ids and
            membership.stream_id == membership.original_stream_id,
        select:
          {membership.event_id,
           {membership.original_stream_id, membership.original_stream_version}}
      )
      |> repo.all()
      |> Map.new()

    if map_size(originals) == length(Enum.uniq(event_ids)),
      do: {:ok, originals},
      else: {:error, :event_not_found}
  end

  defp insert_links(repo, event_ids, originals, stream_id, first_version) do
    rows =
      event_ids
      |> Enum.with_index(first_version)
      |> Enum.map(fn {event_id, version} ->
        {original_stream_id, original_version} = originals[event_id]

        %{
          event_id: event_id,
          stream_id: stream_id,
          stream_version: version,
          original_stream_id: original_stream_id,
          original_stream_version: original_version
        }
      end)

    case repo.insert_all(StreamEvent, rows, on_conflict: :nothing) do
      {count, _} when count == length(rows) ->
        repo.query!("SELECT pg_notify($1, '')", [@channel])
        {:ok, count}

      _ ->
        {:error, :already_linked}
    end
  end

  defp recorded_events do
    from(membership in StreamEvent,
      join: stream in StoredStream,
      on: stream.id == membership.stream_id and is_nil(stream.deleted_at),
      join: event in Event,
      on: event.id == membership.event_id,
      join: original in StoredStream,
      on: original.id == membership.original_stream_id,
      join: positioned in StreamEvent,
      on:
        positioned.event_id == membership.event_id and
          positioned.stream_id == original.partition_stream_id,
      select: %RecordedEvent{
        event_id: event.id,
        event_number: membership.stream_version,
        event_type: event.event_type,
        event_version: event.event_version,
        data: event.data,
        metadata: event.metadata,
        stream_name: original.stream_name,
        stream_version: membership.original_stream_version,
        partition_position: positioned.stream_version,
        causation_id: event.causation_id,
        correlation_id: event.correlation_id,
        created_at: event.created_at
      }
    )
  end
end
