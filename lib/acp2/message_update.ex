defmodule ACP2.MessageUpdate do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  @primary_key false
  embedded_schema do
    field :message_id, :string
    field :content, {:array, :map}
  end

  def changeset(update, attrs) do
    update
    |> cast(attrs, [:message_id, :content])
    |> validate_required([:message_id])
  end
end
