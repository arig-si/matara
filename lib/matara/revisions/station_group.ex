defmodule Matara.Revisions.StationGroup do
  @moduledoc false
  use Matara.Schema

  import Ecto.Changeset
  import Matara.Configuration

  schema "station_groups" do
    belongs_to :revision, Matara.Revisions.Revision
    belongs_to :parent_group, __MODULE__, type: Ecto.UUID
    belongs_to :root_station, Matara.Revisions.Station, type: Ecto.UUID
    field :name, :string
    field :position, :integer, default: 0
  end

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
