defmodule Matara.Execution.SpendTest do
  use Matara.DataCase, async: true

  import ExUnit.CaptureLog
  import Matara.ExecutionFixtures, only: [work_item: 4]

  alias Matara.Execution.Spend
  alias Matara.Execution.WorkerScope
  alias Matara.Work
  alias Matara.WorkSubscribers

  defp usd(nano), do: %{"amount" => nano / 1_000_000_000, "currency" => "USD"}

  defp spent(id) do
    WorkSubscribers.run(WorkSubscribers.all())
    {:ok, item} = Work.fetch_work_item(id)
    item.own_spend_nano
  end

  test "spend the Work Item refuses is not counted as reported, and is reported later" do
    id = work_item(nil, %{}, %{}, budget: 1_000_000)

    log = capture_log(fn -> assert Spend.observe(id, "m", 0, usd(500)) == 0 end)

    assert log =~
             "Could not report 500 nano of spend: {:forbidden, \"Only the Worker of Work Item #{id}"

    assert spent(id) == 0

    :ok = WorkerScope.assign(id)
    WorkSubscribers.run(WorkSubscribers.all())

    assert Spend.observe(id, "m", 0, usd(700)) == 700
    assert spent(id) == 700
  end

  test "a cost that is not in dollars or not a number changes nothing" do
    assert Spend.observe("wi_x", "m", 7, %{"amount" => 1, "currency" => "EUR"}) == 7
    assert Spend.observe("wi_x", "m", 7, nil) == 7
  end
end
