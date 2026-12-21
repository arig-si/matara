defmodule Matara.Revisions.Worker.Workbench do
  @moduledoc false
  use Matara.Schema
  use Matara.OpenApi

  import Ecto.Changeset

  alias Matara.Revisions.Worker

  @max_labels 50
  @max_name 100
  @max_value 200

  @primary_key false
  embedded_schema do
    field :requires, :map, default: %{}
  end

  open_api_property(
    key: :requires,
    schema: %Schema{
      type: :object,
      additionalProperties: %Schema{type: :string, maxLength: 200},
      minProperties: 0,
      maxProperties: 50,
      description:
        "Labels a Workbench Offer must carry, each with the same value, to take this Station's work. At most 50 labels; a name has 1 to 100 characters."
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
    case get_field(changeset, :requires) do
      requires when is_map(requires) and map_size(requires) <= @max_labels ->
        if Enum.all?(requires, &label?/1),
          do: changeset,
          else:
            add_error(
              changeset,
              :requires,
              "must map each label name (1 to #{@max_name} characters) to a string of at most #{@max_value} characters"
            )

      requires when is_map(requires) ->
        add_error(changeset, :requires, "must have at most #{@max_labels} labels")

      _ ->
        add_error(changeset, :requires, "must be an object of string labels")
    end
  end

  defp label?({name, value}) do
    is_binary(name) and name != "" and String.length(name) <= @max_name and is_binary(value) and
      String.length(value) <= @max_value
  end
end
