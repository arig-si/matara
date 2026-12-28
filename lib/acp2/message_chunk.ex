defmodule ACP2.MessageChunk do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  @primary_key false
  embedded_schema do
    field :message_id, :string
    field :content, :map
  end

  def changeset(chunk, attrs) do
    chunk
    |> cast(attrs, [:message_id, :content])
    |> validate_required([:message_id, :content])
  end
end
