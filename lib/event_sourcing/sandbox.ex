defmodule EventSourcing.Sandbox do
  @moduledoc "A partition per test for a repo whose pool is `Ecto.Adapters.SQL.Sandbox`."

  import Ecto.Query

  alias EventSourcing.Stream, as: StoredStream
  alias EventSourcing.Streams

  def partition(repo, partition) do
    if sandbox?(repo), do: own(partition, transaction(repo)), else: partition
  end

  def partition_id(repo, partition_id) do
    if sandbox?(repo), do: own_id(repo, partition_id), else: partition_id
  end

  defp own_id(repo, partition_id) do
    stream_name =
      repo.one!(
        from(stream in StoredStream,
          where: stream.id == ^partition_id,
          select: stream.stream_name
        )
      )

    transaction = transaction(repo)
    partition = StoredStream.partition(stream_name)

    if String.ends_with?(partition, own("", transaction)) do
      partition_id
    else
      {:ok, id} = Streams.create_partition(repo, own(partition, transaction))
      id
    end
  end

  defp sandbox?(repo), do: repo.config()[:pool] == Ecto.Adapters.SQL.Sandbox

  defp own(partition, transaction), do: "#{partition}:#{transaction}"

  defp transaction(repo) do
    %{rows: [[transaction]]} = repo.query!("SELECT pg_current_xact_id()::text")
    transaction
  end
end
