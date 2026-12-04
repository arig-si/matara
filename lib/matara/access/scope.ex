defmodule Matara.Access.Scope do
  @moduledoc """
  The authenticated caller for an Accounts, Floors, or Work operation.

  The install-wide Runtime has no subject. For a runner, the subject is the Work Item, and the Station is derived from it.
  """

  defstruct [:kind, :subject_id, :role, :user, :token_id, :station_id, :run]

  def system, do: %__MODULE__{kind: :system}

  def admin?(%__MODULE__{kind: :person, role: role}), do: role in [:owner, :admin]
  def admin?(%__MODULE__{}), do: false

  def member?(%__MODULE__{kind: :person, role: role}), do: role in [:owner, :admin, :member]
  def member?(%__MODULE__{}), do: false
end
