defmodule Matara.Files.File do
  @moduledoc false
  use Matara.Schema

  @type t :: %__MODULE__{}

  schema "files" do
    field :sha256, :string
    field :media_type, :string
    field :size, :integer
  end
end
