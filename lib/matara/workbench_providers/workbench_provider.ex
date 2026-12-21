defmodule Matara.WorkbenchProviders.WorkbenchProvider do
  @moduledoc false
  use Matara.Schema
  use Matara.OpenApi

  import Ecto.Changeset

  alias Matara.Text
  alias Matara.WorkbenchProviders.FloorGrant

  schema "wp_workbench_providers" do
    field :name, :string

    has_many :floor_grants, FloorGrant, on_replace: :delete

    timestamps(type: :utc_datetime)
  end

  open_api_property(key: :id, schema: uuid())
  open_api_property(key: :name, schema: required_text(200))
  open_api_property(key: :floor_grants, schema: array(object(%{floor_id: uuid()})))

  open_api_schema(
    title: "WorkbenchProvider",
    description: "A service that supplies Workbenches to Matara, and the Floors granted to it.",
    properties: [:id, :name, :floor_grants],
    required: [:id, :name, :floor_grants]
  )

  @doc false
  def changeset(workbench_provider, attrs) do
    workbench_provider
    |> cast(attrs, [:name])
    |> validate_required([:name])
    |> Text.validate(:name, 200, :nonempty_string)
    |> unique_constraint(:name)
    |> cast_assoc(:floor_grants)
  end
end
