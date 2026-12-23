defmodule Matara.Revisions.StationGroup do
  @moduledoc false
  use Matara.Schema
  use Matara.OpenApi

  import Ecto.Changeset
  import Matara.Configuration

  alias Matara.Ids
  alias Matara.TypedId

  schema "station_groups" do
    field :revision_id, TypedId, prefix: Ids.revision_prefix()
    belongs_to :revision, Matara.Revisions.Revision, define_field: false
    belongs_to :parent_group, __MODULE__, type: Ecto.UUID
    belongs_to :root_station, Matara.Revisions.Station, type: Ecto.UUID
    field :name, :string
    field :position, :integer, default: 0
  end

  @uuid %Schema{type: :string, format: :uuid}

  open_api_property(key: :id, schema: @uuid)
  open_api_property(key: :revision_id, schema: id(Ids.revision_prefix()))

  open_api_property(
    key: :name,
    schema: %Schema{
      type: :string,
      minLength: 1,
      maxLength: 64,
      pattern: "^[a-z][a-z0-9-]*$"
    }
  )

  open_api_property(key: :parent_group_id, schema: %{@uuid | nullable: true})
  open_api_property(key: :root_station_id, schema: %{@uuid | nullable: true})

  open_api_property(
    key: :position,
    schema: %Schema{
      type: :integer,
      format: :int64,
      minimum: 0,
      maximum: 9_223_372_036_854_775_807
    }
  )

  open_api_schema(
    title: "StationGroup",
    description: "A node in a Revision's tree that contains Stations.",
    required: [:id, :revision_id, :name, :parent_group_id, :root_station_id, :position],
    properties: [:id, :revision_id, :name, :parent_group_id, :root_station_id, :position]
  )

  def create_changeset(group, attrs) do
    group
    |> cast(attrs, [:name, :parent_group_id, :position], empty_values: [])
    |> validate_required([:name, :parent_group_id, :position])
    |> validate_key(:name)
    |> validate_number(:position,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 9_223_372_036_854_775_807
    )
    |> unique_constraint([:revision_id, :name], error_key: :name)
  end

  def update_changeset(group, attrs) do
    group
    |> cast(attrs, [:parent_group_id, :root_station_id, :position], empty_values: [])
    |> validate_required([:position])
    |> validate_number(:position,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 9_223_372_036_854_775_807
    )
  end
end
