defmodule Matara.Access.Workers.DeleteRevokedTokensTest do
  use Matara.DataCase, async: true
  use Oban.Testing, repo: Matara.Repo

  import Matara.AcceptanceFixtures, only: [user: 1, user_token: 1]

  alias Matara.Access.AccessToken
  alias Matara.Access.Workers.DeleteRevokedTokens

  test "tokens revoked 30 days ago are deleted, and no others" do
    due = token(revoked_at: days_ago(30))
    recent = token(revoked_at: days_ago(29))
    expired = token(expires_at: days_ago(31))
    current = token([])

    assert :ok = perform_job(DeleteRevokedTokens, %{})

    refute Repo.get(AccessToken, due)
    for id <- [recent, expired, current], do: assert(Repo.get(AccessToken, id))
  end

  defp token(changes) do
    %{id: id} = user_token(user(:viewer))
    AccessToken |> Repo.get!(id) |> change(changes) |> Repo.update!()
    id
  end

  defp days_ago(days), do: DateTime.shift(DateTime.utc_now(), day: -days)
end
