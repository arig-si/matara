defmodule Matara.Access.Scope do
  @moduledoc """
  The authenticated caller for an Accounts, Floors, or Work operation.

  The install-wide Runtime has no subject. For a runner, the subject is the Work Item, and the Station is derived from it.
  """

  defstruct [:kind, :subject_id, :role, :user, :token_id, :station_id, :run, :principal]

  def system, do: %__MODULE__{kind: :system}

  defguard is_owner(scope)
           when is_struct(scope, __MODULE__) and scope.kind == :user and scope.role == :owner

  defguard is_admin(scope)
           when is_struct(scope, __MODULE__) and scope.kind == :user and
                  scope.role in [:owner, :admin]

  defguard is_member(scope)
           when is_struct(scope, __MODULE__) and scope.kind == :user and
                  scope.role in [:owner, :admin, :member]

  def admin?(%__MODULE__{} = scope) when is_admin(scope), do: true
  def admin?(%__MODULE__{}), do: false

  def member?(%__MODULE__{} = scope) when is_member(scope), do: true
  def member?(%__MODULE__{}), do: false
end
