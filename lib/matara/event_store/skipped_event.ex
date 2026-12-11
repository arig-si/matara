defmodule Matara.EventStore.SkippedEvent do
  @moduledoc false
  use Ecto.Schema

  schema "event_store_skipped_events" do
    field :subscription_id, :integer
    field :event_number, :integer
    field :error, :string
    field :failures, :integer
    field :created_at, :utc_datetime_usec, read_after_writes: true
  end
end
