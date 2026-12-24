defmodule EventSourcing.Sandbox do
  @moduledoc "Partitions of a test's own, for a repo whose pool is `Ecto.Adapters.SQL.Sandbox`."

  import Ecto.Query

  alias EventSourcing.Stream, as: StoredStream
  alias EventSourcing.Streams

  @doc """
  Creates the test's own partitions. Call it in the test's setup, once the
  sandbox has started. Their names carry the id of the test's transaction, so
  every process on the test's connection finds them.
  """
  def create_partitions(repo, partitions) do
    %{rows: [[transaction]]} = repo.query!("SELECT pg_current_xact_id()::text")

    Enum.each(partitions, fn partition ->
      {:ok, _id} = Streams.create_partition(repo, "#{partition}:#{transaction}")
    end)
  end

  @doc false
  def partition_id(repo, partition_id) do
    if sandbox?(repo) do
      {id, _stream_name} = own!(repo, dynamic([shared], shared.id == ^partition_id), partition_id)
      id
    else
      partition_id
    end
  end

  @doc false
  def stream_name(repo, stream_name) do
    if sandbox?(repo) do
      {_id, own} = own!(repo, dynamic([shared], shared.stream_name == ^stream_name), stream_name)
      own
    else
      stream_name
    end
  end

  defp own!(repo, shared, partition) do
    query =
      from(shared in StoredStream,
        join: own in StoredStream,
        on:
          own.stream_name ==
            fragment("? || ':' || pg_current_xact_id()::text", shared.stream_name),
        where: ^shared,
        select: {own.id, own.stream_name}
      )

    repo.one(query) ||
      raise "this test has no partition of its own for #{inspect(partition)}: " <>
              "call EventSourcing.Sandbox.create_partitions/2 in its setup"
  end

  defp sandbox?(repo), do: repo.config()[:pool] == Ecto.Adapters.SQL.Sandbox
end
