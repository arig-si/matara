defmodule Matara.Extensions.StorageEntry do
  @moduledoc false
  use Matara.OpenApi

  import Ecto.Changeset

  alias Matara.Ids
  alias OpenApiSpex.Schema

  @max_key_bytes 256
  @max_value_bytes 65_536

  @primary_key {:id, TypeID, prefix: Ids.extension_storage_entry_prefix(), type: :uuid,
                read_after_writes: true}
  schema "extension_storage_entries" do
    field :extension_identifier, :string
    field :key, :string
    field :secret, :boolean, default: false
    field :ciphertext, :binary, redact: true
    field :updated_at, :utc_datetime_usec
    field :value, :any, virtual: true, redact: true
  end

  open_api_property(
    key: :key,
    schema: %Schema{type: :string, minLength: 1, maxLength: @max_key_bytes}
  )

  open_api_property(key: :secret, schema: boolean())

  open_api_property(
    key: :value,
    schema: %Schema{
      nullable: true,
      description: "Any JSON value. Left out when the entry is a secret."
    }
  )

  open_api_property(key: :updated_at, schema: timestamp())

  open_api_schema(
    title: "ExtensionStorageEntry",
    description: "A key an Extension stored. A secret's value is never shown.",
    properties: [:key, :secret, :value, :updated_at],
    required: [:key, :secret, :updated_at]
  )

  def key_changeset(entry, params) do
    entry
    |> cast(params, [:key])
    |> validate_required([:key])
    |> validate_length(:key, max: @max_key_bytes, count: :bytes)
    |> validate_format(:key, ~r/\A[^\x00]*\z/, message: "must not contain U+0000")
  end

  def changeset(entry, params) do
    entry
    |> key_changeset(params)
    |> cast(params, [:secret])
    |> validate_required([:secret])
    |> put_value(params)
  end

  defp put_value(changeset, %{"value" => value}) do
    changeset
    |> put_change(:value, JSON.encode!(value))
    |> validate_length(:value, max: @max_value_bytes, count: :bytes)
  end

  defp put_value(changeset, _params), do: add_error(changeset, :value, "can't be blank")
end
