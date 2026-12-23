defmodule Matara.CrossContext.ScheduleFloorHardDeletesTest do
  use Matara.DataCase, async: true
  use Oban.Testing, repo: Matara.Repo

  import Ecto.Query
  import Matara.FloorsFixtures

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.CrossContext
  alias Matara.CrossContext.HardDeleteFloor
  alias Matara.CrossContext.ScheduleFloorHardDeletes
  alias Matara.Floors.Floor

  setup do
    %{scope: Accounts.scope_for_user(AcceptanceFixtures.user(:owner))}
  end

  test "a cron job enqueues one unique hard delete job per due Floor", %{scope: scope} do
    assert {"*/10 * * * *", ScheduleFloorHardDeletes} in cron_entries()

    due = deleted_floor(scope, "Due")
    deleted_floor(scope, "Recent")
    {:ok, _} = CrossContext.create_floor(scope, %{"name" => "Not deleted"})
    backdate(due, 12 * 60)

    assert :ok = perform_job(ScheduleFloorHardDeletes, %{})
    assert :ok = perform_job(ScheduleFloorHardDeletes, %{})

    due_id = to_string(due)
    assert [%Oban.Job{args: %{"floor_id" => ^due_id}}] = all_enqueued(worker: HardDeleteFloor)
    assert Repo.exists?(from f in Floor, where: f.id == ^due)
  end

  defp cron_entries do
    :matara
    |> Application.fetch_env!(Oban)
    |> Keyword.fetch!(:plugins)
    |> Enum.find_value(fn
      {Oban.Plugins.Cron, opts} -> Keyword.fetch!(opts, :crontab)
      _plugin -> nil
    end)
  end
end
