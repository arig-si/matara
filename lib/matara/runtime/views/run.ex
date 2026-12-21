defmodule Matara.Runtime.Views.Run do
  @moduledoc false
  use Matara.OpenApi

  @primary_key false
  embedded_schema do
    field :work_item_id, :string
    field :station_id, Ecto.UUID
    field :desired_state, :map
    field :state, :map
  end

  open_api_property(key: :work_item_id, schema: id("wi"))
  open_api_property(key: :station_id, schema: uuid())

  open_api_property(
    key: :desired_state,
    schema:
      object(%{
        value: enum(~w(running idle stopped)),
        reason:
          nullable(
            enum(
              ~w(customer budget held_gave_up held_crashes held_not_responding held_image_incompatible)
            )
          ),
        detail: nullable(text(2_000)),
        since: timestamp(),
        run: counter(0)
      })
  )

  open_api_property(
    key: :state,
    schema: Matara.OpenApiSchema.CurrentRunResponse.schema().properties.state
  )

  @fields ~w(work_item_id station_id desired_state state)a

  open_api_schema(
    title: "Run",
    description: "What Matara wants of a Work Item's Runner, and what its Runtime reported.",
    properties: @fields,
    required: @fields
  )
end
