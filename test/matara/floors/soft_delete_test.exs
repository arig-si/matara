defmodule Matara.Floors.SoftDeleteTest do
  use MataraWeb.ConnCase, async: true
  use Oban.Testing, repo: Matara.Repo

  import Ecto.Query
  import Matara.AcceptanceFixtures, only: [owner_fixture: 0, request: 4, resource: 4]
  import Matara.CrossContext, only: [hard_delete_floor: 2]

  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.CrossContext.HardDeleteFloor
  alias Matara.CrossContext.ScheduleFloorHardDeletes
  alias Matara.Floors
  alias Matara.Floors.Floor
  alias Matara.Repo

  setup do
    {owner, token} = owner_fixture()
    %{scope: Accounts.scope_for_user(owner), token: token}
  end

  test "a deleted Floor is gone for callers but its row stays", %{token: token} do
    %{"id" => floor} = resource(token, :post, "/floors", %{"name" => "Gone"})

    assert %{"id" => ^floor} = resource(token, :delete, "/floors/#{floor}", %{})

    assert [] = resource(token, :get, "/floors", %{})
    assert token |> request(:get, "/floors/#{floor}/revisions", %{}) |> json_response(404)
    assert token |> request(:get, "/floors/#{floor}/files", %{}) |> json_response(404)

    assert_error_sent 404, fn ->
      request(token, :patch, "/floors/#{floor}", %{"name" => "Back"})
    end

    assert_error_sent 404, fn -> request(token, :delete, "/floors/#{floor}", %{}) end

    assert %DateTime{} = Repo.one!(from f in Floor, where: f.id == ^floor, select: f.deleted_at)
  end

  test "a Floor with a Work Order is not deleted", %{token: token} do
    %{"id" => floor} = resource(token, :post, "/floors", %{"name" => "Busy"})
    [%{"id" => revision}] = resource(token, :get, "/floors/#{floor}/revisions", %{})
    [%{"id" => group}] = resource(token, :get, "/revisions/#{revision}/station-groups", %{})

    %{"id" => lead} =
      resource(token, :post, "/revisions/#{revision}/stations", %{
        "name" => "lead",
        "group_id" => group
      })

    resource(token, :patch, "/station-groups/#{group}", %{"root_station_id" => lead})

    resource(token, :post, "/orders", %{
      "floor_id" => floor,
      "title" => "Keep the Floor",
      "request" => "Use the Floor.",
      "budget_nano" => 1_000
    })

    assert %{"errors" => %{"work_orders" => ["are still associated with this entry"]}} =
             token |> request(:delete, "/floors/#{floor}", %{}) |> json_response(422)

    assert nil == Repo.one!(from f in Floor, where: f.id == ^floor, select: f.deleted_at)
    assert [%{"id" => ^floor}] = resource(token, :get, "/floors", %{})
  end

  test "a deleted Floor's name stays taken until the hard delete", %{token: token} do
    %{"id" => floor} = resource(token, :post, "/floors", %{"name" => "Reserved"})
    %{"id" => other} = resource(token, :post, "/floors", %{"name" => "Other"})
    resource(token, :delete, "/floors/#{floor}", %{})

    assert token |> request(:post, "/floors", %{"name" => "Reserved"}) |> json_response(422)

    assert token
           |> request(:patch, "/floors/#{other}", %{"name" => "Reserved"})
           |> json_response(422)

    backdate(floor, 12 * 60)
    assert {:ok, ^floor} = hard_delete_floor(Scope.system(), floor)

    assert %{"name" => "Reserved"} = resource(token, :post, "/floors", %{"name" => "Reserved"})
  end

  test "a Floor is due for the hard delete 12 hours after its deletion", %{token: token} do
    %{"id" => floor} = resource(token, :post, "/floors", %{"name" => "Waiting"})
    resource(token, :delete, "/floors/#{floor}", %{})

    assert {:ok, []} = Floors.floors_due_for_hard_delete(Scope.system())

    backdate(floor, 12 * 60 - 1)
    assert {:ok, []} = Floors.floors_due_for_hard_delete(Scope.system())

    backdate(floor, 12 * 60)
    assert {:ok, [^floor]} = Floors.floors_due_for_hard_delete(Scope.system())
  end

  test "the hard delete removes a deleted Floor", %{token: token} do
    %{"id" => floor} = resource(token, :post, "/floors", %{"name" => "Removed"})
    resource(token, :delete, "/floors/#{floor}", %{})

    assert {:ok, ^floor} = hard_delete_floor(Scope.system(), floor)
    refute Repo.exists?(from f in Floor, where: f.id == ^floor)
  end

  test "the hard delete leaves Floors that are not deleted", %{token: token} do
    %{"id" => floor} = resource(token, :post, "/floors", %{"name" => "Kept"})
    assert {:ok, []} = Floors.floors_due_for_hard_delete(Scope.system())
    assert {:error, :not_found} = hard_delete_floor(Scope.system(), floor)
    assert [%{"id" => ^floor}] = resource(token, :get, "/floors", %{})
  end

  test "only the system scope runs the hard delete", %{scope: scope, token: token} do
    %{"id" => floor} = resource(token, :post, "/floors", %{"name" => "Scoped"})
    resource(token, :delete, "/floors/#{floor}", %{})
    backdate(floor, 12 * 60)

    assert {:error, :forbidden} = Floors.floors_due_for_hard_delete(scope)
    assert {:error, :forbidden} = hard_delete_floor(scope, floor)
  end

  test "a cron job enqueues one unique hard delete job per due Floor", %{token: token} do
    assert {"*/10 * * * *", ScheduleFloorHardDeletes} in cron_entries()

    %{"id" => due} = resource(token, :post, "/floors", %{"name" => "Due"})
    %{"id" => recent} = resource(token, :post, "/floors", %{"name" => "Recent"})
    resource(token, :post, "/floors", %{"name" => "Live"})
    resource(token, :delete, "/floors/#{due}", %{})
    resource(token, :delete, "/floors/#{recent}", %{})
    backdate(due, 12 * 60)

    assert :ok = perform_job(ScheduleFloorHardDeletes, %{})
    assert :ok = perform_job(ScheduleFloorHardDeletes, %{})

    assert [%Oban.Job{args: %{"floor_id" => ^due}}] = all_enqueued(worker: HardDeleteFloor)
    assert Repo.exists?(from f in Floor, where: f.id == ^due)
  end

  test "the hard delete job removes its Floor as the system", %{token: token} do
    %{"id" => floor} = resource(token, :post, "/floors", %{"name" => "Job"})
    resource(token, :delete, "/floors/#{floor}", %{})
    backdate(floor, 12 * 60)

    assert :ok = perform_job(HardDeleteFloor, %{floor_id: floor})
    refute Repo.exists?(from f in Floor, where: f.id == ^floor)

    assert :ok = perform_job(HardDeleteFloor, %{floor_id: floor})
  end

  defp backdate(floor, minutes) do
    deleted_at = DateTime.shift(DateTime.utc_now(), minute: -minutes)
    Repo.update_all(from(f in Floor, where: f.id == ^floor), set: [deleted_at: deleted_at])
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
