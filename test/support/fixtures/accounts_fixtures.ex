defmodule Matara.AccountsFixtures do
  @moduledoc false
  import Ecto.Query

  alias Matara.Accounts
  alias Matara.Accounts.User
  alias Matara.Accounts.UserToken
  alias Matara.Repo

  def unique_user_email, do: "user#{System.unique_integer()}@example.com"

  def user_fixture(attrs \\ %{}) do
    attrs = Enum.into(attrs, %{email: unique_user_email()})

    %User{}
    |> User.email_changeset(attrs)
    |> User.confirm_changeset(%{confirmed_at: DateTime.utc_now(:second)})
    |> Repo.insert!()
  end

  def user_scope_fixture, do: Accounts.scope_for_user(user_fixture())
  def user_scope_fixture(user), do: Accounts.scope_for_user(user)

  def override_token_authenticated_at(token, authenticated_at) do
    Repo.update_all(from(row in UserToken, where: row.token == ^token),
      set: [authenticated_at: authenticated_at]
    )
  end

  def override_token_inserted_at(token, inserted_at) do
    Repo.update_all(from(row in UserToken, where: row.token == ^token),
      set: [inserted_at: inserted_at]
    )
  end
end
