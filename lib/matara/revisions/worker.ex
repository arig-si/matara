defmodule Matara.Revisions.Worker do
  @moduledoc false
  use Matara.Schema
  use Matara.OpenApi

  import Ecto.Changeset

  alias Matara.Revisions.Worker.Llm

  @primary_key false
  embedded_schema do
    embeds_one :llm, Llm, defaults_to_struct: true, on_replace: :update
  end

  open_api_property(key: :llm, schema: Matara.OpenApiSchema.LlmWorkerResponse.schema())

  open_api_schema(
    title: "Worker",
    description:
      "How a Station's work is done. It has exactly one key, naming the kind of Worker.",
    properties: [:llm],
    required: [:llm]
  )

  def changeset(worker, attrs) when is_map(attrs) do
    worker
    |> cast(attrs, [])
    |> refuse_other_keys(attrs, ["llm"], "must have exactly one key, llm")
    |> require_key(attrs, "llm", "must have exactly one key, llm")
    |> cast_embed(:llm, required: true)
  end

  def changeset(worker, _attrs),
    do: worker |> change() |> add_error(:base, "must be an object with exactly one key, llm")

  def require_key(changeset, attrs, key, message) do
    if Enum.any?(Map.keys(attrs), &(to_string(&1) == key)),
      do: changeset,
      else: add_error(changeset, :base, message)
  end

  def refuse_other_keys(changeset, attrs, allowed, message) do
    unknown = attrs |> Map.keys() |> Enum.map(&to_string/1) |> Kernel.--(allowed)
    if unknown == [], do: changeset, else: add_error(changeset, :base, message, keys: unknown)
  end
end
