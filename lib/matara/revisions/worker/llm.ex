defmodule Matara.Revisions.Worker.Llm do
  @moduledoc false
  use Matara.Schema
  use Matara.OpenApi

  import Ecto.Changeset

  alias Matara.Revisions.Worker
  alias Matara.Revisions.Worker.WorkbenchSpec

  @primary_key false
  embedded_schema do
    field :harness, :map, default: %{"ducktory" => %{}}
    embeds_one :workbench, WorkbenchSpec, on_replace: :delete
  end

  open_api_property(
    key: :harness,
    schema: %Schema{
      type: :object,
      minProperties: 1,
      maxProperties: 1,
      example: %{"claude-code" => %{}},
      additionalProperties: %Schema{type: :object},
      description:
        "Exactly one key, the Harness's name, holding that Harness's settings as written."
    }
  )

  open_api_property(
    key: :workbench,
    schema: nullable(Matara.OpenApiSchema.WorkbenchSpecResponse.schema())
  )

  open_api_schema(
    title: "LlmWorker",
    description: "A Worker that does its work through an agent of a Harness.",
    properties: [:harness, :workbench],
    required: [:harness]
  )

  def changeset(llm, attrs) when is_map(attrs) do
    llm
    |> cast(attrs, [:harness])
    |> Worker.refuse_other_keys(
      attrs,
      ~w(harness workbench),
      "has only the keys harness and workbench"
    )
    |> Worker.require_key(attrs, "harness", "must name its Harness")
    |> validate_harness()
    |> cast_embed(:workbench)
  end

  def changeset(llm, _attrs), do: llm |> change() |> add_error(:base, "must be an object")

  defp validate_harness(changeset) do
    case get_field(changeset, :harness) do
      harness when map_size(harness) == 1 ->
        [{name, settings}] = Map.to_list(harness)

        cond do
          not valid_name?(name) -> add_error(changeset, :harness, "must be named by a key")
          not is_map(settings) -> add_error(changeset, :harness, "settings must be an object")
          true -> changeset
        end

      _ ->
        add_error(changeset, :harness, "must have exactly one key, the Harness's name")
    end
  end

  defp valid_name?(name), do: is_binary(name) and name =~ ~r/\A[a-z][a-z0-9-]{0,63}\z/
end
