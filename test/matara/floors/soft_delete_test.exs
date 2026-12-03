defmodule Matara.Floors.SoftDeleteTest do
  use MataraWeb.ConnCase, async: false
  use Oban.Testing, repo: Matara.Repo

  import Matara.AcceptanceFixtures, only: [owner_fixture: 0, request: 4, resource: 4]

  import Ecto.Query

  alias Matara.Accounts.Scope
  alias Matara.{Floors, Repo}
  alias Matara.Floors.{Floor, HardDeleteFloors}

  setup do
    {owner, token} = owner_fixture()
    %{scope: Scope.for_user(owner), token: token}
  end

  test "a deleted Floor is gone for callers but its row stays", %{token: token} do
    %{"id" => floor, "default_revision_id" => revision} =
      resource(token, :post, "/floors", %{"name" => "Gone"})

    assert %{"id" => ^floor} = resource(token, :delete, "/floors/#{floor}", %{})

    assert [] = resource(token, :get, "/floors", %{})
    assert token |> request(:get, "/floors/#{floor}/revisions", %{}) |> json_response(404)
    assert token |> request(:get, "/revisions/#{revision}/groups", %{}) |> json_response(404)
    assert token |> request(:get, "/floors/#{floor}/files", %{}) |> json_response(404)

    assert token
           |> request(:patch, "/floors/#{floor}", %{"name" => "Back"})
           |> json_response(404)

    assert token |> request(:delete, "/floors/#{floor}", %{}) |> json_response(404)

    assert %DateTime{} = Repo.one!(from f in Floor, where: f.id == ^floor, select: f.deleted_at)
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
    assert {:ok, [^floor]} = Floors.hard_delete_floors(Scope.system())

    assert %{"name" => "Reserved"} = resource(token, :post, "/floors", %{"name" => "Reserved"})
  end

  test "the hard delete waits 12 hours after the deletion", %{token: token} do
    %{"id" => floor} = resource(token, :post, "/floors", %{"name" => "Waiting"})
    resource(token, :delete, "/floors/#{floor}", %{})

    assert {:ok, []} = Floors.hard_delete_floors(Scope.system())

    backdate(floor, 12 * 60 - 1)
    assert {:ok, []} = Floors.hard_delete_floors(Scope.system())
    assert Repo.exists?(from f in Floor, where: f.id == ^floor)

    backdate(floor, 12 * 60)
    assert {:ok, [^floor]} = Floors.hard_delete_floors(Scope.system())
    refute Repo.exists?(from f in Floor, where: f.id == ^floor)
  end

  test "the hard delete leaves Floors that are not deleted", %{token: token} do
    %{"id" => floor} = resource(token, :post, "/floors", %{"name" => "Kept"})
    assert {:ok, []} = Floors.hard_delete_floors(Scope.system())
    assert [%{"id" => ^floor}] = resource(token, :get, "/floors", %{})
  end

  test "only the system scope runs the hard delete", %{scope: scope} do
    assert {:error, :forbidden} = Floors.hard_delete_floors(scope)
  end

  test "a cron job runs the hard delete as the system", %{token: token} do
    assert {"*/10 * * * *", HardDeleteFloors} in cron_entries()

    %{"id" => floor} = resource(token, :post, "/floors", %{"name" => "Cron"})
    resource(token, :delete, "/floors/#{floor}", %{})
    backdate(floor, 12 * 60)

    assert :ok = perform_job(HardDeleteFloors, %{})
    refute Repo.exists?(from f in Floor, where: f.id == ^floor)
  end

  defp backdate(floor, minutes) do
    deleted_at = DateTime.add(DateTime.utc_now(), -minutes, :minute)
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
