defmodule Matara.Schema do
  @moduledoc """
  The kinds of schema in Matara:

    * `use Matara.Schema`: a table with database-generated UUIDv7 IDs
    * `use Matara.Schema, :view`: a projection of events
    * `use Matara.Schema, :event`: an event

  A schema that declares OpenAPI shapes also uses `Matara.OpenApi`.
  """

  defmacro __using__(kind) do
    quote do
      use Ecto.Schema

      unquote(kind(kind))
    end
  end

  defp kind([]) do
    quote do
      @primary_key {:id, :binary_id, read_after_writes: true}
      @foreign_key_type :binary_id
    end
  end

  defp kind(:view) do
    quote do
      import Ecto.Query

      alias Ecto.Multi
      alias Matara.Ids
    end
  end

  defp kind(:event) do
    quote do
      alias Matara.Ids

      @primary_key false
    end
  end
end
