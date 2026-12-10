defmodule Matara.Floors.Policy do
  @moduledoc false
  @behaviour Bodyguard.Policy

  import Matara.Access.Scope, only: [is_admin: 1, is_member: 1, is_owner: 1]

  alias Matara.Access.Scope

  @floor_reads [:list_floors_by_name, :get_floor]
  @floor_writes [:create_floor, :update_floor, :delete_floor]
  @system_actions [:list_floors, :hard_delete_floor, :write_file] ++ @floor_reads ++ @floor_writes

  @impl true
  def authorize(action, %Scope{kind: :system}, _params) when action in @system_actions, do: true

  def authorize(:list_floors, %Scope{kind: kind}, _params)
      when kind in [:runtime, :user, :runner],
      do: true

  def authorize(action, %Scope{kind: :user}, _params) when action in @floor_reads, do: true
  def authorize(action, scope, _params) when action in @floor_writes and is_admin(scope), do: true

  def authorize(:read_file, %Scope{kind: kind}, _params) when kind in [:user, :runner], do: true
  def authorize(:write_file, scope, _params) when is_member(scope), do: true

  def authorize(action, %Scope{kind: :user}, _params)
      when action in [:list_secrets, :get_secret],
      do: true

  def authorize(action, scope, _params)
      when action in [:write_secret, :delete_secret] and is_owner(scope),
      do: true

  def authorize(_action, _scope, _params), do: false
end
