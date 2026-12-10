defmodule Matara.EventStore.ProjectionPosition do
  @moduledoc false
  use Ecto.Schema

  schema "event_store_projections" do
    field :partition_stream_id, :integer
    field :name, :string
    field :last_seen, :integer, default: 0
    field :created_at, :utc_datetime_usec, read_after_writes: true
  end
end
