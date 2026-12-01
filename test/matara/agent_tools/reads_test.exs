defmodule Matara.AgentTools.ReadsTest do
  use Matara.DataCase, async: true

  alias Matara.{Accounts, AcceptanceFixtures, Floors, Work}
  alias Matara.Accounts.Scope
  alias Matara.AgentTools.Reads
  alias Matara.Work.Item

  test "inbox returns formatted messages and advances the runner's cursor" do
    customer = Scope.for_user(AcceptanceFixtures.person(:owner))
    {:ok, floor} = Floors.create_floor(customer, %{"name" => "Inbox tool"})
    {:ok, %{data: [group]}} = Floors.list_groups(customer, floor.default_revision_id, %{})

    {:ok, _station} =
      Floors.create_station(customer, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "supplier"
      })

    {:ok, %{root_item_id: id}} =
      Work.submit_order(customer, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Read the input",
        "budget_nano" => 1_000_000_000
      })

    {:ok, %{token: runtime_token}} =
      Accounts.issue_runtime_token(customer.user.email)

    {:ok, runtime} = Accounts.authenticate_token(runtime_token)
    {:ok, %{token: token}} = Accounts.mint_runner_token(runtime, id, %{"run" => 1})
    {:ok, runner} = Accounts.authenticate_token(token)
    {:ok, question} = Work.ask_question(runner, id, %{"text" => "Which input?"})
    {:ok, _question} = Work.answer_question(customer, question.id, %{"answer" => "The brief."})

    assert Repo.get!(Item, id).cursor == 0

    expected =
      "1 new, oldest first:\n\n1. Answer to your Question #{question.id}, from #{customer.user.email}:\nThe brief."

    assert {:ok, ^expected} = Reads.call("inbox", runner, %{})
    assert %Item{cursor: cursor} = Repo.get!(Item, id)
    assert cursor > 0
    assert {:ok, "Nothing new."} = Reads.call("inbox", runner, %{})
    assert %Item{cursor: ^cursor} = Repo.get!(Item, id)
  end
end
