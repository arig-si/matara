defmodule MataraWeb.WorkItemMcp.ReadsTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Revisions
  alias Matara.Runtime
  alias Matara.Work
  alias Matara.Work.Views.WorkItemInbox
  alias Matara.WorkProjections
  alias MataraWeb.WorkItemMcp.Reads

  test "inbox returns formatted messages and advances the runner's cursor" do
    projections = WorkProjections.start()
    customer = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    {:ok, floor} = CrossContext.create_floor(customer, %{"name" => "Inbox tool"})
    {:ok, %{data: [group]}} = Revisions.list_groups(customer, floor.default_revision_id, %{})

    {:ok, _station} =
      ByID.create_station(customer, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "supplier"
      })

    {:ok, %{root_work_item_id: id}} =
      Work.submit_work_order(customer, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Read the input",
        "budget_nano" => 1_000_000_000
      })

    id = to_string(id)

    {:ok, %{token: runtime_token}} =
      Accounts.issue_runtime_token(customer.user.email)

    {:ok, runtime} = CrossContext.authenticate_token(runtime_token)
    {:ok, %{token: token}} = Runtime.mint_runner_token(runtime, id, %{"run" => 1})
    {:ok, runner} = CrossContext.authenticate_token(token)
    {:ok, ask} = Work.post_ask(runner, id, %{"text" => "Which input?"})
    {:ok, _ask} = Work.post_answer(customer, to_string(ask.id), %{"answer" => "The brief."})
    WorkProjections.settle(projections)

    assert read_up_to(id) == 0

    expected =
      "1 new, oldest first:\n\n1. Answer to your Ask #{ask.id}, from #{customer.user.email}:\nThe brief."

    assert {:ok, ^expected} = Reads.call("inbox", runner, %{})
    cursor = read_up_to(id)
    assert cursor > 0
    assert {:ok, "Nothing new."} = Reads.call("inbox", runner, %{})
    assert read_up_to(id) == cursor
  end

  defp read_up_to(id), do: Repo.get!(WorkItemInbox, id).read_up_to
end
