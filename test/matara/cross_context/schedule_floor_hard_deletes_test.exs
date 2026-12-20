defmodule Matara.CrossContext.ScheduleFloorHardDeletesTest do
  use Matara.DataCase, async: true
  use Oban.Testing, repo: Matara.Repo

  import Ecto.Query

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.CrossContext.HardDeleteFloor
  alias Matara.CrossContext.ScheduleFloorHardDeletes
  alias Matara.Floors.Floor

  setup do
    %{scope: Accounts.scope_for_user(AcceptanceFixtures.user(:owner))}
  end

  defp backdate(floor, minutes) do
    deleted_at = DateTime.shift(DateTime.utc_now(), minute: -minutes)
    Repo.update_all(from(f in Floor, where: f.id == ^floor), set: [deleted_at: deleted_at])
  end

  defp deleted_floor(scope, name) do
    {:ok, %{id: floor}} = CrossContext.create_floor(scope, %{"name" => name})
    {:ok, _} = ByID.delete_floor(scope, floor)
    floor
  end

  test "a cron job enqueues one unique hard delete job per due Floor", %{scope: scope} do
    assert {"*/10 * * * *", ScheduleFloorHardDeletes} in cron_entries()

    due = deleted_floor(scope, "Due")
    deleted_floor(scope, "Recent")
    {:ok, _} = CrossContext.create_floor(scope, %{"name" => "Live"})
    backdate(due, 12 * 60)

    assert :ok = perform_job(ScheduleFloorHardDeletes, %{})
    assert :ok = perform_job(ScheduleFloorHardDeletes, %{})

    assert [%Oban.Job{args: %{"floor_id" => ^due}}] = all_enqueued(worker: HardDeleteFloor)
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
