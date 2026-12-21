defmodule Matara.Revisions.Worker.Workbench do
  @moduledoc false
  use Matara.Schema
  use Matara.OpenApi

  import Ecto.Changeset

  alias Matara.Revisions.Worker

  @primary_key false
  embedded_schema do
    field :requires, :map, default: %{}
  end

  open_api_property(
    key: :requires,
    schema: %Schema{
      type: :object,
      additionalProperties: %Schema{type: :string, maxLength: 200},
      description:
        "Labels a Workbench Offer must carry, each with the same value, to take this Station's work."
    }
  )

  open_api_schema(
    title: "WorkbenchRequirements",
    description: "What a Station requires of its Workbench.",
    properties: [:requires],
    required: [:requires]
  )

  def changeset(workbench, attrs) when is_map(attrs) do
    workbench
    |> cast(attrs, [:requires])
    |> Worker.refuse_other_keys(attrs, ["requires"], "has only the key requires")
    |> validate_requires()
  end

  def changeset(workbench, _attrs),
    do: workbench |> change() |> add_error(:base, "must be an object")

  defp validate_requires(changeset) do
    requires = get_field(changeset, :requires)

    if Enum.all?(requires, fn {name, value} -> name != "" and is_binary(value) end),
      do: changeset,
      else: add_error(changeset, :requires, "must map each label to a string")
  end
end
