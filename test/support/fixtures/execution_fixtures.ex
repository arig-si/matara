defmodule Matara.ExecutionFixtures do
  @moduledoc false

  import Matara.WorkFixtures, only: [floor_fixture: 0, submit_work_order: 2]

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.Revisions
  alias Matara.WorkbenchProviders

  @owner %Scope{kind: :user, role: :owner}

  def work_item(provider, requires \\ %{}, settings \\ %{"model" => "m"}) do
    floor = floor_fixture()
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, %{data: [station]}} = Revisions.list_stations(owner, floor.default_revision_id, %{})

    {:ok, _} =
      ByID.update_station(owner, station.id, %{
        "worker" => %{
          "llm" => %{
            "harness" => %{"claude-code" => settings},
            "workbench" => %{"requires" => requires}
          }
        }
      })

    if provider, do: grant(provider, floor.id)

    {:ok, work_order, _} =
      submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Deliver",
        "supplying_station_id" => station.id,
        "budget_nano" => 1_000_000_000_000
      })

    to_string(work_order.root_work_item_id)
  end

  def grant(provider, floor_id) do
    {:ok, _} =
      WorkbenchProviders.update_workbench_provider(@owner, provider, %{
        floor_grants: [%{floor_id: floor_id}]
      })
  end
end
