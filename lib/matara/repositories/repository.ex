defmodule Matara.Repositories.Repository do
  @moduledoc false
  use Matara.Schema
  use Matara.OpenApi

  import Ecto.Changeset

  alias Matara.Ids
  alias Matara.Input
  alias Matara.TypedId

  @name ~r/\A[A-Za-z0-9][A-Za-z0-9_-]{0,62}\z/

  @type t :: %__MODULE__{}

  schema "repositories" do
    field :work_order_id, :string
    field :floor_id, TypedId, prefix: Ids.floor_prefix()
    field :name, :string
    field :deliverable, :boolean, default: false
  end

  open_api_property(key: :id, schema: uuid())
  open_api_property(key: :work_order_id, schema: id("wo"))
  open_api_property(key: :name, schema: %{text(63) | pattern: "^[A-Za-z0-9][A-Za-z0-9_-]*$"})
  open_api_property(key: :deliverable, schema: boolean())

  open_api_schema(
    title: "Repository",
    description: "An empty-at-first git Repository of a Work Order.",
    properties: [:id, :work_order_id, :name, :deliverable],
    required: [:id, :work_order_id, :name, :deliverable]
  )

  def name_format, do: @name

  def prepare(%{work_order_id: work_order_id, floor_id: floor_id}, attrs) do
    case Map.get(attrs, "deliverable", false) do
      deliverable when is_boolean(deliverable) ->
        %__MODULE__{
          id: Ecto.UUID.generate(version: 7),
          work_order_id: work_order_id,
          floor_id: floor_id,
          deliverable: deliverable
        }
        |> cast(attrs, [:name], empty_values: [])
        |> validate_required(:name)
        |> validate_format(:name, @name)
        |> unique_constraint(:name, name: :repositories_work_order_id_name_index)
        |> then(&if(&1.valid?, do: {:ok, &1}, else: {:error, &1}))

      _ ->
        Input.invalid_input(:deliverable, "must be a boolean")
    end
  end

  def project(repository), do: Map.take(repository, [:id, :work_order_id, :name, :deliverable])
end
