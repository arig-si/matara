defmodule Matara.Revisions.StationSetup do
  @moduledoc false
  use Matara.OpenApi

  alias Matara.Ids
  alias Matara.TypedId

  @primary_key false
  embedded_schema do
    field :station_id, Ecto.UUID
    field :floor_revision_id, TypedId, prefix: Ids.revision_prefix()
    field :load_on_start, {:array, :string}
    field :skills, {:array, :map}
  end

  open_api_property(key: :station_id, schema: uuid())
  open_api_property(key: :floor_revision_id, schema: id(Ids.revision_prefix()))
  open_api_property(key: :load_on_start, schema: array(key()))

  open_api_property(
    key: :skills,
    schema: array(object(%{name: key(), sha256: text(64), size: integer(0)}))
  )

  @fields ~w(station_id floor_revision_id load_on_start skills)a

  open_api_schema(
    title: "StationSetup",
    description: "What a Runner installs before its Station starts.",
    properties: @fields,
    required: @fields
  )
end
