defmodule Matara.Revisions.SecretReferenceStatus do
  @moduledoc false
  use Matara.OpenApi

  @primary_key false
  embedded_schema do
    field :name, :string
    field :set, :boolean
  end

  open_api_property(key: :name, schema: key())
  open_api_property(key: :set, schema: boolean())

  open_api_schema(
    title: "SecretReferenceStatus",
    description: "A secret a Revision refers to, and whether its Floor has it set.",
    properties: [:name, :set],
    required: [:name, :set]
  )
end
