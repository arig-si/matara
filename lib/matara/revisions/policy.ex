defmodule Matara.Revisions.Policy do
  @moduledoc false
  @behaviour Bodyguard.Policy

  import Matara.Access.Scope, only: [is_admin: 1, is_member: 1]

  alias Matara.Access.Scope

  @user_reads [
    :list_revisions,
    :get_group,
    :list_groups,
    :list_stations,
    :get_station,
    :list_floor_revisions,
    :read_revision_contents
  ]
  @reference_reads [:list_extension_references, :list_secret_references]
  @writes [
    :create_first_revision,
    :update_revision,
    :fork_revision,
    :create_group,
    :update_group,
    :delete_group,
    :create_station,
    :update_station,
    :delete_station,
    :create_skill,
    :delete_skill
  ]

  @impl true
  def authorize(:get_revision, %Scope{kind: kind}, _params) when kind in [:user, :system],
    do: true

  def authorize(:get_revision, _scope, _params),
    do: {:error, {:forbidden, "Only a user can read a Revision."}}

  def authorize(action, %Scope{kind: kind}, _params)
      when action in @user_reads and kind in [:user, :system], do: true

  def authorize(:get_station, _scope, _params),
    do: {:error, {:forbidden, "Only a user can read a Station."}}

  def authorize(:get_group, _scope, _params),
    do: {:error, {:forbidden, "Only a user can read a Station Group."}}

  def authorize(action, %Scope{kind: :user}, _params) when action in @reference_reads, do: true

  def authorize(:get_skill, scope, _params) when is_admin(scope), do: true

  def authorize(:list_skills, scope, _params) when is_admin(scope), do: true

  def authorize(:list_skills, _scope, _params),
    do: {:error, {:forbidden, "Only an owner or an admin can list Skills."}}

  def authorize(:freeze_for_order, %Scope{kind: :system}, _params), do: true
  def authorize(:freeze_for_order, scope, _params) when is_member(scope), do: true

  def authorize(action, %Scope{kind: :system}, _params)
      when action in @writes or action == :delete_floor_skills, do: true

  def authorize(action, scope, _params) when action in @writes and is_admin(scope), do: true

  def authorize(_action, _scope, _params), do: false
end
