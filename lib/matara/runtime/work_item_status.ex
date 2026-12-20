defmodule Matara.Runtime.WorkItemStatus do
  @moduledoc false
  use ExOpenApiUtils

  import Matara.OpenApi

  @primary_key false
  embedded_schema do
    field :run, :any, virtual: true
    field :approval_waiting, :boolean
    field :setup_output, :string
  end

  open_api_property(
    key: :run,
    schema: %OpenApiSpex.Schema{
      oneOf: [Matara.OpenApiSchema.CurrentRunResponse],
      nullable: true
    }
  )

  open_api_property(key: :approval_waiting, schema: boolean())

  open_api_property(
    key: :setup_output,
    schema: %{
      nullable(text(2_000))
      | description: "Null unless the Runtime raised a gave_up Blocker."
    }
  )

  open_api_schema(
    title: "WorkItemStatus",
    description:
      "What the Runtime knows about a Work Item: its current Run and whether an Approval Request waits on it.",
    properties: [:run, :approval_waiting, :setup_output],
    required: [:run, :approval_waiting]
  )
end
