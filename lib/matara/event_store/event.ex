defmodule Matara.EventStore.Event do
  @moduledoc false
  use Ecto.Schema

  @primary_key {:id, Ecto.UUID, autogenerate: [version: 7]}

  schema "event_store_events" do
    field :event_type, :string
    field :event_version, :integer
    field :data, :map
    field :metadata, :map
    field :causation_id, Ecto.UUID
    field :correlation_id, Ecto.UUID
    field :created_at, :utc_datetime_usec, read_after_writes: true
  end
end
