defmodule Matara.Extensions.StorageEntry do
  @moduledoc false
  use Matara.OpenApi

  alias Matara.Ids
  alias OpenApiSpex.Schema

  @primary_key {:id, TypeID, prefix: Ids.extension_storage_entry_prefix(), type: :uuid}
  schema "extension_storage_entries" do
    field :extension_identifier, :string
    field :key, :string
    field :secret, :boolean
    field :ciphertext, :binary, redact: true
    field :updated_at, :utc_datetime_usec
    field :value, :any, virtual: true, redact: true
  end

  open_api_property(key: :key, schema: %Schema{type: :string, minLength: 1, maxLength: 256})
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
end
