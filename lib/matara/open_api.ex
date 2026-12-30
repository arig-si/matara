defmodule Matara.OpenApi do
  @moduledoc """
  `use Matara.OpenApi` lets a schema declare its OpenAPI shapes with
  `open_api_property` and `open_api_schema`, and imports the helpers below.
  It keeps `Ecto.Changeset.cast/4` as Ecto defines it.
  """

  alias OpenApiSpex.Schema

  defmacro __using__(_opts) do
    quote do
      use ExOpenApiUtils

      import Ecto.Changeset, only: []
      import ExOpenApiUtils.Changeset, only: []
      import Matara.OpenApi
    end
  end

  def id(prefix), do: %Schema{type: :string, pattern: "^#{prefix}_[0-7][0-9a-hjkmnp-tv-z]{25}$"}

  defmacro history_entry_properties(kinds) do
    quote do
      open_api_property(key: :seq, schema: integer(1))
      open_api_property(key: :at, schema: timestamp())
      open_api_property(key: :kind, schema: enum(unquote(kinds)))

      open_api_property(
        key: :actor,
        schema: object(%{kind: enum(~w(user station system)), id: nullable(uuid())})
      )

      open_api_property(key: :work_order_id, schema: id("wo"))
      open_api_property(key: :work_item_id, schema: id("wi"))
    end
  end

  def free_object, do: %Schema{type: :object, additionalProperties: true}

  def key, do: %Schema{type: :string, minLength: 1, maxLength: 64, pattern: "^[a-z][a-z0-9-]*$"}
  def keys(max), do: %Schema{type: :array, items: key(), maxItems: max, uniqueItems: true}

  def configuration_object,
    do: %Schema{type: :object, description: "Opaque JSON object of up to 65,536 bytes."}

  def uuid, do: %Schema{type: :string, format: :uuid}
  def boolean, do: %Schema{type: :boolean}
  def text, do: %Schema{type: :string}
  def text(max), do: %Schema{type: :string, maxLength: max}
  def required_text(max), do: %Schema{type: :string, minLength: 1, maxLength: max}
  def timestamp, do: %Schema{type: :string, format: :"date-time"}
  def date, do: %Schema{type: :string, format: :date}
  def counter(minimum), do: %Schema{type: :integer, minimum: minimum}
  def enum(values), do: %Schema{type: :string, enum: values}

  def integer(minimum),
    do: %Schema{
      type: :integer,
      minimum: minimum,
      format: :int64,
      maximum: 9_223_372_036_854_775_807
    }

  def nanodollars(minimum \\ -Matara.Money.max_nano()),
    do: %{integer(minimum) | maximum: Matara.Money.max_nano()}

  def nullable(schema), do: %{schema | nullable: true}

  def object(properties, required \\ nil) do
    required = required || Map.keys(properties)

    %Schema{
      type: :object,
      properties: properties,
      required: if(required == [], do: nil, else: Enum.sort(required)),
      additionalProperties: false
    }
  end

  def array(items), do: %Schema{type: :array, items: items}
end
