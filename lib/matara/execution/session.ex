defmodule Matara.Execution.Session do
  @moduledoc "A conversation with a Harness on a Workbench of its own, from the request for it until it is closed."
  use Ecto.Schema

  import Ecto.Changeset

  alias Matara.Access.Principal
  alias Matara.Ids

  @primary_key {:id, TypeID, prefix: Ids.session_prefix(), type: :uuid, autogenerate: false}
  schema "execution_sessions" do
    field :floor_id, TypeID, prefix: Ids.floor_prefix(), type: :uuid
    field :principal, Principal
    field :harness, :string
    field :settings, :map, default: %{}
    field :requires, :map, default: %{}
    field :instructions, :string
    field :setup, :string
    field :env, :map, default: %{}
    field :extensions, :map, default: %{}
    field :context, :map, default: %{}
    field :prompt, :string
    field :version, :integer, default: 0
    field :close_requested_at, :utc_datetime_usec
    field :closed_at, :utc_datetime_usec
    field :failure_reason, :string
    field :failure_detail, :string

    timestamps(type: :utc_datetime_usec)
  end

  @required [:id, :floor_id, :principal, :harness, :instructions]
  @optional [:settings, :requires, :setup, :env, :extensions, :context]

  def changeset(session, attrs) do
    session
    |> cast(attrs, @required ++ @optional)
    |> validate_required(@required)
    |> unique_constraint(:principal)
  end
end
