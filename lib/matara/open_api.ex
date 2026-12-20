defmodule Matara.OpenApi do
  @moduledoc false

  alias OpenApiSpex.Schema

  def id(prefix), do: %Schema{type: :string, pattern: "^#{prefix}_[0-7][0-9a-hjkmnp-tv-z]{25}$"}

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

  def work_item_state,
    do: enum(~w(in_handoff pushed_back in_work in_review paused accepted cancelled))
end
