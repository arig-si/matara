defmodule Matara.Revisions.ExtensionReferenceStatus do
  @moduledoc false
  use Matara.OpenApi

  @primary_key false
  embedded_schema do
    field :identifier, :string
    field :registered, :boolean
  end

  open_api_property(
    key: :identifier,
    schema: Matara.OpenApiSchema.ExtensionResponse.schema().properties.identifier
  )

  open_api_property(key: :registered, schema: boolean())

  open_api_schema(
    title: "ExtensionReferenceStatus",
    description: "An Extension a Revision refers to, and whether it is registered.",
    properties: [:identifier, :registered],
    required: [:identifier, :registered]
  )
end
