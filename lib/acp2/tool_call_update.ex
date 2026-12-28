defmodule ACP2.ToolCallUpdate do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  @primary_key false
  embedded_schema do
    field :tool_call_id, :string
  end

  def changeset(update, attrs) do
    update
    |> cast(attrs, [:tool_call_id])
    |> validate_required([:tool_call_id])
  end
end
