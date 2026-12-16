defmodule Matara.WorkbenchProviders.WorkbenchProvider do
  @moduledoc false
  use Matara.Schema

  import Ecto.Changeset

  alias Matara.Configuration
  alias Matara.WorkbenchProviders.FloorGrant

  schema "workbench_providers" do
    field :name, :string
    field :key_digest, :binary, redact: true, load_in_query: false
    field :credential_id, Ecto.UUID
    has_many :grants, FloorGrant, foreign_key: :provider_id
  end

  def registration(attrs) do
    %__MODULE__{}
    |> cast(attrs, [:name])
    |> validate_required(:name)
    |> Configuration.validate_key(:name)
    |> unique_constraint(:name)
  end

  def issue_key(provider) do
    key = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    changeset = change(provider, credential_id: Ecto.UUID.generate(), key_digest: digest(key))
    {changeset, key}
  end

  def digest(key), do: :crypto.hash(:sha256, key)
end
