defmodule Matara.EventStore.Subscription do
  use Ecto.Schema

  schema "event_store_subscriptions" do
    field :name, :string
    field :stream_name, :string
    field :last_seen, :integer, default: 0
    field :created_at, :utc_datetime_usec, read_after_writes: true
  end
end
