defmodule Matara.EventStore.StreamEvent do
  @moduledoc false
  use Ecto.Schema

  @primary_key false

  schema "event_store_stream_events" do
    field :event_id, Ecto.UUID, primary_key: true
    field :stream_id, :integer, primary_key: true
    field :stream_version, :integer
    field :original_stream_id, :integer
    field :original_stream_version, :integer
  end
end
