defmodule Matara.Access.Scope do
  @moduledoc """
  The authenticated caller for an Accounts, Floors, or Work operation.

  For a Worker, the subject is the Work Item.
  """

  alias Matara.Access.Principal

  defstruct [:kind, :subject_id, :role, :user, :token_id, :principal]

  def system, do: %__MODULE__{kind: :system}

  def for_principal(%Principal{kind: "worker", id: id} = principal),
    do: %__MODULE__{kind: :worker, subject_id: id, principal: principal}

  defguard is_owner(scope)
           when is_struct(scope, __MODULE__) and scope.kind == :user and scope.role == :owner

  defguard is_admin(scope)
           when is_struct(scope, __MODULE__) and scope.kind == :user and
                  scope.role in [:owner, :admin]

  defguard is_member(scope)
           when is_struct(scope, __MODULE__) and scope.kind == :user and
                  scope.role in [:owner, :admin, :member]

  def member?(%__MODULE__{} = scope) when is_member(scope), do: true
  def member?(%__MODULE__{}), do: false
end
