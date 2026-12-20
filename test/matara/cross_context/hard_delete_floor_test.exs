defmodule Matara.CrossContext.HardDeleteFloorTest do
  use Matara.DataCase, async: true
  use Oban.Testing, repo: Matara.Repo

  import Ecto.Query

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.CrossContext.HardDeleteFloor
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

  test "the hard delete job removes its Floor as the system", %{scope: scope} do
    floor = deleted_floor(scope, "Job")
    backdate(floor, 12 * 60)

    assert :ok = perform_job(HardDeleteFloor, %{floor_id: floor})
    refute Repo.exists?(from f in Floor, where: f.id == ^floor)

    assert :ok = perform_job(HardDeleteFloor, %{floor_id: floor})
  end
end
