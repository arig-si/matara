defmodule Matara.Revisions.Revision do
  @moduledoc false
  use Matara.Schema
  use Matara.OpenApi

  import Ecto.Changeset
  import Matara.Configuration

  alias Matara.Ids

  @primary_key {:id, TypeID, prefix: Ids.revision_prefix(), type: :uuid, read_after_writes: true}
  schema "revisions" do
    field :floor_id, TypeID, prefix: Ids.floor_prefix(), type: :uuid
    belongs_to :floor, Matara.Floors.Floor, define_field: false
    field :number, :integer
    field :frozen, :boolean, default: false
    field :runtime, :map, default: %{}
    field :handoff_rounds, :integer, default: 5
    field :load_on_start, {:array, :string}, default: []

    has_many :stations, Matara.Revisions.Station, preload_order: [:position, :name, :id]
    has_many :groups, Matara.Revisions.StationGroup, preload_order: [:position, :name, :id]
    has_many :skills, Matara.Revisions.Skill, preload_order: [:name]
  end

  open_api_property(key: :id, schema: id(Ids.revision_prefix()))
  open_api_property(key: :floor_id, schema: id(Ids.floor_prefix()))
  open_api_property(key: :number, schema: integer(1))
  open_api_property(key: :frozen, schema: boolean())
  open_api_property(key: :runtime, schema: configuration_object())
  open_api_property(key: :handoff_rounds, schema: integer(0))
  open_api_property(key: :load_on_start, schema: keys(25))

  @fields ~w(id floor_id number frozen runtime handoff_rounds load_on_start)a

  open_api_schema(
    title: "Revision",
    description: "A version of a Floor's configuration.",
    properties: @fields,
    required: @fields
  )

  def changeset(revision, attrs) do
    revision
    |> cast(attrs, [:runtime, :handoff_rounds, :load_on_start],
      empty_values: [],
      force_changes: true
    )
    |> validate_required([:handoff_rounds])
    |> validate_number(:handoff_rounds,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 9_223_372_036_854_775_807
    )
    |> validate_keys(:load_on_start, 25)
    |> validate_object(:runtime)
    |> validate_change(:runtime, fn :runtime, runtime ->
      for {key, present?} <- [
            {"runtime.floor_services", Map.has_key?(runtime, "floor_services")},
            {"runtime.docker.pull", match?(%{"pull" => _}, Map.get(runtime, "docker"))}
          ],
          present?,
          do: {:runtime, "#{key} has been removed"}
    end)
  end
end
