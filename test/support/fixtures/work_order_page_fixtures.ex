defmodule Matara.WorkOrderPageFixtures do
  @moduledoc false
  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Revisions
  alias Matara.Runtime
  alias Matara.Work
  alias Matara.WorkProjections

  def floor_with_stations do
    projections = WorkProjections.start()
    owner = AcceptanceFixtures.user(:owner)
    customer = Accounts.scope_for_user(owner)
    {:ok, floor} = CrossContext.create_floor(customer, %{"name" => "Page Floor"})
    {:ok, %{data: [group]}} = Revisions.list_groups(customer, floor.default_revision_id, %{})

    for name <- ["builder", "tester"] do
      {:ok, _station} =
        ByID.create_station(customer, floor.default_revision_id, %{
          "group_id" => group.id,
          "name" => name
        })
    end

    {:ok, %{token: token}} = Accounts.issue_runtime_token(customer.user.email)
    {:ok, runtime} = CrossContext.authenticate_token(token)

    %{
      owner: owner,
      customer: customer,
      floor: floor,
      runtime: runtime,
      projections: projections
    }
  end

  def submit(%{customer: customer, floor: floor}, attrs \\ %{}) do
    {:ok, order} =
      Work.submit_work_order(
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

  def settle(%{projections: projections}), do: WorkProjections.settle(projections)

  def runner(%{runtime: runtime}, item_id) do
    {:ok, %{token: token}} = Runtime.mint_runner_token(runtime, item_id, %{"run" => 1})
    {:ok, runner} = CrossContext.authenticate_token(token)
    runner
  end

  def commit(runner, item_id) do
    {:ok, _item} = Work.act(runner, item_id, "commit", %{"understanding" => "Ready"})
    :ok
  end

  def work(%{runtime: runtime}, runner, item_id) do
    {:ok, _} = Runtime.report_actual(runtime, item_id, %{"value" => "running", "run" => 1})
    {:ok, _} = Runtime.report_session(runner, item_id, %{"status" => "working", "run" => 1})
  end

  def child(runner, parent_id, attrs \\ %{}) do
    {:ok, child} =
      Work.create_child(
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
    {:ok, _} = Work.report_spend(runner, item_id, %{"amount_nano" => nano, "model" => "qa"})
    :ok
  end

  def deliver(runner, item_id, result \\ "# Done\n\nIt works.") do
    {:ok, _item} = Work.act(runner, item_id, "return", %{"result" => result})
    :ok
  end
end
