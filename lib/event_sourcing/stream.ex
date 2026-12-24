defmodule EventSourcing.Stream do
  @moduledoc false
  use Ecto.Schema

  @partition_prefix "$all:"

  schema "event_store_streams" do
    field :stream_name, :string
    field :partition_stream_id, :integer
    field :stream_type, :string
    field :stream_version, :integer, default: 0
    field :created_at, :utc_datetime_usec, read_after_writes: true
    field :deleted_at, :utc_datetime_usec
  end

  def partition_name(partition) when is_binary(partition) and partition != "",
    do: @partition_prefix <> partition

  def partition(@partition_prefix <> partition), do: partition

  def partition_name?(stream_name), do: String.starts_with?(stream_name, @partition_prefix)
end
