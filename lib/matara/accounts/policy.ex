defmodule Matara.Accounts.Policy do
  @moduledoc false
  @behaviour Bodyguard.Policy

  import Matara.Access.Scope, only: [is_admin: 1, is_owner: 1]

  alias Matara.Access.AccessToken
  alias Matara.Access.Scope
  alias Matara.Accounts.User
  alias Matara.Accounts.UserPrincipal

  @impl true
  def authorize(action, scope, _params)
      when action in [:list_users, :create_user, :create_access_token] and is_owner(scope),
      do: true

  def authorize(:get_user, scope, %User{}) when is_admin(scope), do: true
  def authorize(:get_user, %Scope{kind: :user, subject_id: id}, %User{id: id}), do: true

  def authorize(:delete_access_token, scope, %AccessToken{}) when is_admin(scope), do: true

  # A user sees their own tokens, but only an Owner or an admin revokes one.
  def authorize(:delete_access_token, %Scope{} = scope, %AccessToken{principal: principal}) do
    case {scope, UserPrincipal.from_principal(principal)} do
      {%Scope{kind: :user, subject_id: id}, {:ok, %UserPrincipal{user_id: id}}} -> false
      _ -> {:error, :token_not_found}
    end
  end

  def authorize(_action, _scope, _params), do: false
end
