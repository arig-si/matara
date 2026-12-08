defmodule Matara.WorkOrderPageFixtures do
  alias Matara.{AcceptanceFixtures, Accounts, CrossContext, Revisions, Work}

  def floor_with_stations do
    owner = AcceptanceFixtures.person(:owner)
    customer = Accounts.scope_for_user(owner)
    {:ok, floor} = CrossContext.create_floor(customer, %{"name" => "Page Floor"})
    {:ok, %{data: [group]}} = Revisions.list_groups(customer, floor.default_revision_id, %{})

    for name <- ["builder", "tester"] do
      {:ok, _station} =
        Revisions.create_station(customer, floor.default_revision_id, %{
          "group_id" => group.id,
          "name" => name
        })
    end

    {:ok, %{token: token}} = Accounts.issue_runtime_token(customer.user.email)
    {:ok, runtime} = CrossContext.authenticate_token(token)

    %{owner: owner, customer: customer, floor: floor, runtime: runtime}
  end

  def submit(%{customer: customer, floor: floor}, attrs \\ %{}) do
    {:ok, order} =
      Work.submit_order(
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

    order
  end

  def runner(%{runtime: runtime}, item_id) do
    {:ok, %{token: token}} = Work.mint_runner_token(runtime, item_id, %{"run" => 1})
    {:ok, runner} = CrossContext.authenticate_token(token)
    runner
  end

  def commit(runner, item_id) do
    {:ok, _item} = Work.act(runner, item_id, "commit", %{"understanding" => "Ready"})
  end

  def work(%{runtime: runtime}, runner, item_id) do
    {:ok, _} = Work.report_actual(runtime, item_id, %{"value" => "running", "run" => 1})
    {:ok, _} = Work.report_session(runner, item_id, %{"status" => "working", "run" => 1})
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

    child
  end

  def spend(runner, item_id, nano) do
    {:ok, _} = Work.report_spend(runner, item_id, %{"amount_nano" => nano, "model" => "qa"})
  end

  def deliver(runner, item_id, result \\ "# Done\n\nIt works.") do
    {:ok, _item} = Work.act(runner, item_id, "return", %{"result" => result})
  end
end
