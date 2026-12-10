defmodule Matara.Revisions.Policy do
  @moduledoc false
  @behaviour Bodyguard.Policy

  import Matara.Access.Scope, only: [is_admin: 1, is_member: 1]

  alias Matara.Access.Scope

  @topology_reads [:get_revision, :list_revisions, :get_group, :list_groups, :list_stations]
  @contents_reads [:list_floor_revisions, :read_revision_contents]
  @reference_reads [:list_extension_references, :list_secret_references]
  @runner_reads [:runner_station, :agent_configuration, :resolve_mcp_server]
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
  def authorize(action, %Scope{kind: kind}, _params)
      when action in @topology_reads and kind in [:system, :user, :runner],
      do: true

  def authorize(action, %Scope{kind: kind}, _params)
      when action in @contents_reads and kind in [:user, :system],
      do: true

  def authorize(action, %Scope{kind: :user}, _params) when action in @reference_reads, do: true

  # A Station carries a setup script and MCP servers that a runner's view leaves out,
  # so a runner reads Stations through the lists only.
  def authorize(:get_station, %Scope{kind: kind}, _params) when kind in [:system, :user], do: true

  def authorize(:get_skill, scope, _params) when is_admin(scope), do: true
  def authorize(:get_skill, %Scope{kind: :runner}, _params), do: true

  def authorize(action, %Scope{kind: kind}, _params)
      when action in @runner_reads and kind in [:runner, :system],
      do: true

  def authorize(:freeze_for_order, %Scope{kind: :system}, _params), do: true
  def authorize(:freeze_for_order, scope, _params) when is_member(scope), do: true

  def authorize(action, %Scope{kind: :system}, _params)
      when action in @writes or action == :delete_floor_skills,
      do: true

  def authorize(action, scope, _params) when action in @writes and is_admin(scope), do: true

  def authorize(_action, _scope, _params), do: false
end
