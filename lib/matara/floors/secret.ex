defmodule Matara.Floors.Secret do
  @moduledoc false
  use Ecto.Schema

  @primary_key false
  schema "floor_secrets" do
    field :floor_id, :binary_id, primary_key: true
    field :name, :string, primary_key: true
    field :ciphertext, :binary, redact: true
    field :last_set_at, :utc_datetime_usec
  end
end
