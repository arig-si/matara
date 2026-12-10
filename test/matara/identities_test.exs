defmodule Matara.IdentitiesTest do
  use Matara.DataCase, async: true

  import Matara.CrossContext, only: [authenticate_token: 1]
  alias Matara.{Accounts, CrossContext}
  alias Matara.Access.{AccessToken, Principal, Scope, Tokens}

  import Matara.AcceptanceFixtures, only: [person_token: 1]
  import Matara.AccountsFixtures

  test "person credentials revoke independently and resolve current roles" do
    admin = admin_scope()
    viewer = user_scope_fixture()
    viewer_id = viewer.subject_id
    %{id: first_id, token: first} = person_token(viewer.user)
    %{id: second_id, token: second} = person_token(viewer.user)

    assert {:ok, %Scope{kind: :person, subject_id: ^viewer_id} = first_scope} =
             authenticate_token(first)

    assert {:error, :token_not_found} =
             CrossContext.revoke_token(user_scope_fixture(), first_id)

    assert {:error, :forbidden} = CrossContext.revoke_token(first_scope, first_id)

    assert {:ok, %{id: ^first_id, kind: :person, subject_id: ^viewer_id} = metadata} =
             CrossContext.revoke_token(admin, first_id)

    assert map_size(metadata) == 3
    assert {:error, :token_not_found} = CrossContext.refresh_scope(first_scope)
    assert {:error, :token_not_found} = authenticate_token(first)

    assert {:ok, %Scope{token_id: ^second_id} = second_scope} =
             authenticate_token(second)

    viewer.user |> change(role: :member) |> Repo.update!()

    assert {:ok, %Scope{role: :member}} = CrossContext.refresh_scope(second_scope)
    assert {:ok, %Scope{role: :member}} = authenticate_token(second)
  end

  test "a token whose principal kind has no owner does not authenticate" do
    principal = %Principal{kind: "robot", id: "r2"}
    {:ok, %{id: id, token: raw}} = Tokens.create(%AccessToken{principal: principal})

    assert {:error, :unknown_principal_kind} = authenticate_token(raw)
    assert {:error, :unknown_principal_kind} = CrossContext.revoke_token(admin_scope(), id)

    assert {:error, :unknown_principal_kind} =
             CrossContext.refresh_scope(%Scope{kind: :person, token_id: id})
  end

  test "a token needs a principal" do
    assert {:error, changeset} = Tokens.create(%AccessToken{})
    assert %{principal: ["can't be blank"]} = errors_on(changeset)
  end

  defp admin_scope do
    user = user_fixture() |> change(role: :admin) |> Repo.update!()
    Accounts.scope_for_user(user)
  end
end
