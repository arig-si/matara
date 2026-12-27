defmodule ACP2.PromptResponse do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  @primary_key false
  embedded_schema do
    field :message_id, :string
  end

  def changeset(response, attrs) do
    response
    |> cast(attrs, [:message_id])
    |> validate_required([:message_id])
  end
end
