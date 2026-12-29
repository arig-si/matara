defmodule ACP2.BackgroundWork do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Changeset

  alias ACP2.OpenEnum

  @ids %{terminal: :terminal_id, tool_call: :tool_call_id, subagent: :session_id}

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
    case Map.fetch(@ids, get_field(changeset, :type)) do
      {:ok, id} -> changeset |> cast(attrs, [id]) |> validate_required([id])
      :error -> changeset
    end
  end
end
