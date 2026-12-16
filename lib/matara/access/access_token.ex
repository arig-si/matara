defmodule Matara.Access.AccessToken do
  @moduledoc false
  use Matara.Schema

  import Ecto.Changeset

  alias Matara.Access.Principal

  schema "access_tokens" do
    field :digest, :binary, redact: true
    field :token, :string, virtual: true, redact: true
    field :principal, Principal
    field :name, :string
  end

  def issued_at(%__MODULE__{id: id}) do
    {:ok, <<milliseconds::48, _::80>>} = Ecto.UUID.dump(id)
    DateTime.from_unix!(milliseconds, :millisecond)
  end

  def changeset(token, attrs) do
    token
    |> cast(attrs, [:principal, :token, :digest])
    |> validate_required([:principal, :token, :digest])
    |> unique_constraint(:digest)
  end
end
