defmodule Matara.WorkOrderPageFixtures do
  @moduledoc false

  import Matara.FloorsFixtures, only: [unique_floor_name: 1]
  import Matara.RuntimeFixtures, only: [current_run_fixture: 2]
  import Matara.WorkFixtures, only: [act: 4, create_child: 3, report_spend: 3, worker_scope: 1]

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Revisions
  alias Matara.WorkSubscribers

  def floor_with_stations do
    subscribers = WorkSubscribers.all()
    owner = AcceptanceFixtures.user(:owner)
    customer = Accounts.scope_for_user(owner)

    {:ok, floor} =
      CrossContext.create_floor(customer, %{"name" => unique_floor_name("Page Floor")})

    {:ok, %{data: [group]}} = Revisions.list_groups(customer, floor.default_revision_id, %{})

    for name <- ["builder", "tester"] do
      {:ok, _station} =
        ByID.create_station(customer, floor.default_revision_id, %{
          "group_id" => group.id,
          "name" => name
        })
    end

    %{
      owner: owner,
      customer: customer,
      floor: floor,
      subscribers: subscribers
    }
  end

  def submit(%{customer: customer, floor: floor}, attrs \\ %{}) do
    {:ok, order, _version} =
      Matara.WorkFixtures.submit_work_order(
        customer,
        Map.merge(
          %{
            "floor_id" => floor.id,
            "title" => "Ship the page",
            "request" => "Build the page.",
            "budget_nano" => 1_000_000_000
          },
          attrs
        )
      )

    %{id: to_string(order.id), root_item_id: to_string(order.root_work_item_id)}
  end

  def settle(%{subscribers: subscribers}), do: WorkSubscribers.run(subscribers)

  def runner(_ctx, item_id), do: worker_scope(item_id)

  def commit(runner, item_id) do
    {:ok, _item} = act(runner, item_id, "commit", %{"understanding" => "Ready"})
    :ok
  end

  def work(_ctx, _runner, item_id) do
    current_run_fixture(item_id, %{
      session: %{"status" => "working", "since" => DateTime.utc_now(), "run" => 1}
    })
  end

  def child(runner, parent_id, attrs \\ %{}) do
    {:ok, child} =
      create_child(
        runner,
        parent_id,
        Map.merge(
          %{
            "supplier" => "tester",
            "title" => "Check it",
            "request" => "Check the page.",
            "budget_nano" => 100_000_000
          },
          attrs
        )
      )

    %{id: to_string(child.id)}
  end

  def spend(runner, item_id, nano) do
    {:ok, _, _version} =
      report_spend(runner, item_id, %{"amount_nano" => nano, "model" => "qa"})

    :ok
  end

  def deliver(runner, item_id, result \\ "# Done\n\nIt works.") do
    {:ok, _item} = act(runner, item_id, "return", %{"result" => result})
    :ok
  end
end
