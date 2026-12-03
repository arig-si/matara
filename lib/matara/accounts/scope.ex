defmodule Matara.Accounts.Scope do
  @moduledoc """
  The authenticated caller for an Accounts, Floors, or Work operation.

  The install-wide Runtime has no subject. For a runner, the subject is the Work Item, and the Station is derived from it.
  """

  alias Matara.Accounts.User

  defstruct [:kind, :subject_id, :role, :user, :token_id, :station_id, :run]

  @doc "Creates a scope for a user authenticated through the generated session."
  def for_user(%User{} = user) do
    %__MODULE__{kind: :person, subject_id: user.id, role: user.role, user: user}
  end

  def for_user(nil), do: nil

  @doc """
  The scope of Matara's own storage code.

  Only `Matara.Files` accepts it, after a context has authorized the caller.
  No other context accepts it, and the web layer never builds it.
  """
  def system, do: %__MODULE__{kind: :system}

  def admin?(%__MODULE__{kind: :person, role: role}), do: role in [:owner, :admin]
  def admin?(%__MODULE__{}), do: false

  def member?(%__MODULE__{kind: :person, role: role}), do: role in [:owner, :admin, :member]
  def member?(%__MODULE__{}), do: false
end
