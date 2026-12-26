defmodule Matara.IdentitiesTest do
  use Matara.DataCase, async: true

  import Matara.AcceptanceFixtures, only: [user_token: 1, user_token: 2]
  import Matara.AccountsFixtures
  import Matara.CrossContext, only: [authenticate_token: 1]

  alias Matara.Access
  alias Matara.Access.AccessToken
  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.CrossContext

  test "user credentials revoke independently and resolve current roles" do
    admin = admin_scope()
    viewer = user_scope_fixture()
    viewer_id = viewer.subject_id
    %{id: first_id, token: first} = user_token(viewer.user)
    %{id: second_id, token: second} = user_token(viewer.user)

    assert {:ok, %Scope{kind: :user, subject_id: ^viewer_id} = first_scope} =
             authenticate_token(first)

    assert {:error, :not_found} =
             CrossContext.revoke_token(user_scope_fixture(), first_id)

    assert {:error, :forbidden} = CrossContext.revoke_token(first_scope, first_id)

    assert {:ok, %AccessToken{id: ^first_id, principal: %Principal{kind: "user", id: ^viewer_id}}} =
             CrossContext.revoke_token(admin, first_id)

    assert {:error, :not_found} = CrossContext.refresh_scope(first_scope)
    assert {:error, :not_found} = authenticate_token(first)

    assert {:ok, %Scope{token_id: ^second_id} = second_scope} =
             authenticate_token(second)

    viewer.user |> change(role: :member) |> Repo.update!()

    assert {:ok, %Scope{role: :member}} = CrossContext.refresh_scope(second_scope)
    assert {:ok, %Scope{role: :member}} = authenticate_token(second)
  end

  test "an expired token does not authenticate or refresh a scope" do
    expires_at = DateTime.shift(DateTime.utc_now(), minute: -1)
    %{id: id, token: raw} = user_token(user_fixture(), expires_at: expires_at)

    assert {:error, :invalid_token} = authenticate_token(raw)

    assert {:error, :invalid_token} =
             CrossContext.refresh_scope(%Scope{kind: :user, token_id: id})
  end

  test "refreshing a signed-in user's scope keeps when they signed in" do
    signed_in_at = DateTime.shift(DateTime.utc_now(:second), minute: -30)
    user = %{user_fixture() | authenticated_at: signed_in_at}
    scope = Accounts.scope_for_user(user)

    user |> change(role: :admin) |> Repo.update!()

    assert {:ok, %Scope{role: :admin, user: refreshed}} = CrossContext.refresh_scope(scope)
    assert refreshed.authenticated_at == signed_in_at
    refute Accounts.sudo_mode?(refreshed)
  end

  test "requesting a change to a taken email is refused before anything is written" do
    taken = user_fixture().email

    assert {:error, changeset} =
             Accounts.request_user_email_change(user_fixture(), %{email: taken}, & &1)

    assert %{email: ["has already been taken"]} = errors_on(changeset)
  end

  test "a Worker's token authenticates as that Worker" do
    principal = %Principal{kind: "worker", id: "wi_1"}
    {:ok, %{id: id, token: raw}} = Access.create_token(%{principal: principal})

    assert {:ok, %Scope{kind: :worker, principal: ^principal, token_id: ^id}} =
             authenticate_token(raw)
  end

  test "a token whose principal kind has no owner does not authenticate" do
    principal = %Principal{kind: "robot", id: "r2"}
    {:ok, %{id: id, token: raw}} = Access.create_token(%{principal: principal})

    assert {:error, :not_user_principal} = authenticate_token(raw)
    assert {:error, :unsupported_principal} = CrossContext.revoke_token(admin_scope(), id)

    assert {:error, :not_user_principal} =
             CrossContext.refresh_scope(%Scope{kind: :user, token_id: id})
  end

  test "a token needs a principal" do
    assert {:error, changeset} = Access.create_token(%{})
    assert %{principal: ["can't be blank"]} = errors_on(changeset)
  end

  defp admin_scope do
    user = user_fixture() |> change(role: :admin) |> Repo.update!()
    Accounts.scope_for_user(user)
  end
end
