defmodule Matara.IdentitiesTest do
  use Matara.DataCase, async: true

  alias Matara.{Accounts, CrossContext}
  alias Matara.Access.Scope

  import Matara.AcceptanceFixtures, only: [person_token: 1]
  import Matara.AccountsFixtures

  test "person credentials revoke independently and resolve current roles" do
    admin = admin_scope()
    viewer = user_scope_fixture()
    viewer_id = viewer.subject_id
    %{id: first_id, token: first} = person_token(viewer.user)
    %{id: second_id, token: second} = person_token(viewer.user)

    assert {:ok, %Scope{kind: :person, subject_id: ^viewer_id} = first_scope} =
             Accounts.authenticate_token(first)

    assert {:error, :not_found} = CrossContext.revoke_token(user_scope_fixture(), first_id)
    assert {:error, :forbidden} = CrossContext.revoke_token(first_scope, first_id)

    assert {:ok, %{id: ^first_id, kind: :person, subject_id: ^viewer_id} = metadata} =
             CrossContext.revoke_token(admin, first_id)

    assert map_size(metadata) == 3
    assert {:error, :not_found} = Accounts.refresh_scope(first_scope)
    assert {:error, :unauthenticated} = Accounts.authenticate_token(first)

    assert {:ok, %Scope{token_id: ^second_id} = second_scope} =
             Accounts.authenticate_token(second)

    viewer.user |> change(role: :member) |> Repo.update!()

    assert {:ok, %Scope{role: :member}} = Accounts.refresh_scope(second_scope)
    assert {:ok, %Scope{role: :member}} = Accounts.authenticate_token(second)
  end

  defp admin_scope do
    user = user_fixture() |> change(role: :admin) |> Repo.update!()
    Accounts.scope_for_user(user)
  end
end
