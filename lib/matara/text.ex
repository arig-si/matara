defmodule Matara.Text do
  @moduledoc false
  import Ecto.Changeset

  def validate(changeset, field, limit, rule \\ :string) do
    validate_change(changeset, field, fn _, text -> errors(field, text, rule, limit) end)
  end

  def errors(field, text, rule, limit) do
    cond do
      not String.valid?(text) or String.contains?(text, <<0>>) ->
        [{field, "contains an invalid character"}]

      limit != nil and String.length(text) > limit ->
        [{field, {"must be at most %{max} characters", [max: limit]}}]

      rule == :nonempty_string and text == "" ->
        [{field, "can't be blank"}]

      rule == :nonblank_string and String.trim(text) == "" ->
        [{field, "can't be blank"}]

      true ->
        []
    end
  end
end
