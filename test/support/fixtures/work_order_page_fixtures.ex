defmodule Matara.WorkOrderPageFixtures do
  @moduledoc false

  import Matara.FloorsFixtures, only: [unique_floor_name: 1]
  import Matara.WorkFixtures, only: [act: 4, create_child: 3, report_spend: 3, worker_scope: 1]

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Timesheets
  alias Matara.Work.Views.WorkItem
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

  def worker(_ctx, item_id), do: worker_scope(item_id)

  def commit(worker, item_id) do
    {:ok, _item} = act(worker, item_id, "commit", %{"understanding" => "Ready"})
    :ok
  end

  def work(ctx, _worker, item_id) do
    settle(ctx)
    item = Repo.get!(WorkItem, item_id)
    {:ok, timesheet} = Timesheets.create_timesheet(Scope.system(), item)
    :ok = Timesheets.turn_started(Scope.system(), timesheet, DateTime.utc_now())
  end

  def child(worker, parent_id, attrs \\ %{}) do
    {:ok, child} =
      create_child(
        worker,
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

  def spend(worker, item_id, nano) do
    {:ok, _, _version} =
      report_spend(worker, item_id, %{"amount_nano" => nano, "model" => "qa"})

    :ok
  end

  def deliver(worker, item_id, result \\ "# Done\n\nIt works.") do
    {:ok, _item} = act(worker, item_id, "return", %{"result" => result})
    :ok
  end
end
