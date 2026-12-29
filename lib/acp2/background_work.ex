defmodule ACP2.BackgroundWork do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  alias ACP2.OpenEnum

  @primary_key false
  embedded_schema do
    field :type, OpenEnum, values: [:terminal, :tool_call, :subagent]
    field :terminal_id, :string
    field :tool_call_id, :string
    field :session_id, :string
  end

  def changeset(work, attrs) do
    work
    |> cast(attrs, [:type])
    |> validate_required([:type])
    |> cast_id(attrs)
  end

  defp cast_id(changeset, attrs) do
    case get_field(changeset, :type) do
      :terminal -> require_id(changeset, attrs, :terminal_id)
      :tool_call -> require_id(changeset, attrs, :tool_call_id)
      :subagent -> require_id(changeset, attrs, :session_id)
      _unknown -> changeset
    end
  end

  defp require_id(changeset, attrs, id),
    do: changeset |> cast(attrs, [id]) |> validate_required([id])
end
