defmodule Matara.Schema do
  @moduledoc "Defaults for schemas with database-generated UUIDv7 IDs."

  defmacro __using__(_opts) do
    quote do
      use Ecto.Schema

      @primary_key {:id, :binary_id, read_after_writes: true}
      @foreign_key_type :binary_id
    end
  end
end
