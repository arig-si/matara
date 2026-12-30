defmodule Matara.ValidationErrors do
  @moduledoc false

  def traverse_errors(changeset),
    do: Ecto.Changeset.traverse_errors(changeset, &interpolate_error/1)

  def interpolate_error({message, opts}) do
    Regex.replace(~r/%{(\w+)}/, message, fn _, key ->
      opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
    end)
  end
end
