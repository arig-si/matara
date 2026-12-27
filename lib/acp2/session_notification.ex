defmodule ACP2.SessionNotification do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  alias ACP2.Wire

  @primary_key false
  embedded_schema do
    field :session_id, :string
    field :update, :map
  end

  def changeset(notification, wire) do
    notification
    |> Wire.cast(wire, [:session_id, :update])
    |> validate_required([:session_id, :update])
  end
end
