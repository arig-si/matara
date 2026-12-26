defmodule Matara.Access.Workers.DeleteRevokedTokensTest do
  use Matara.DataCase, async: true
  use Oban.Testing, repo: Matara.Repo

  import Matara.AcceptanceFixtures, only: [user: 1, user_token: 2]

  alias Matara.Access.AccessToken
  alias Matara.Access.Workers.DeleteRevokedTokens

  test "the job is scheduled" do
    assert List.keymember?(cron_entries(), DeleteRevokedTokens, 1)
  end

  test "tokens revoked 30 days ago are deleted, and no others" do
    viewer = user(:viewer)
    due = user_token(viewer, revoked_at: days_ago(30))
    recent = user_token(viewer, revoked_at: days_ago(29))
    expired = user_token(viewer, expires_at: days_ago(31))
    current = user_token(viewer, [])

    assert :ok = perform_job(DeleteRevokedTokens, %{})

    refute Repo.get(AccessToken, due.id)
    for token <- [recent, expired, current], do: assert(Repo.get(AccessToken, token.id))
  end

  defp cron_entries do
    {_, opts} =
      :matara
      |> Application.fetch_env!(Oban)
      |> Keyword.fetch!(:plugins)
      |> List.keyfind!(Oban.Plugins.Cron, 0)

    Keyword.fetch!(opts, :crontab)
  end

  defp days_ago(days), do: DateTime.shift(DateTime.utc_now(), day: -days)
end
