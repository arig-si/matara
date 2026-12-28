defmodule Matara.Execution.SpendTest do
  use Matara.DataCase, async: true

  import ExUnit.CaptureLog
  import Matara.ExecutionFixtures, only: [work_item: 4]

  alias Matara.Execution.Spend
  alias Matara.Work
  alias Matara.WorkSubscribers

  defp usd(nano), do: %{amount: nano / 1_000_000_000, currency: "USD"}

  defp spent(id) do
    WorkSubscribers.run(WorkSubscribers.all())
    {:ok, item} = Work.fetch_work_item(id)
    item.own_spend_nano
  end

  test "what a cost adds to the last one is spend of the Work Item" do
    id = work_item(nil, %{}, %{}, budget: 1_000_000)

    assert Spend.observe(id, "m", 0, usd(500)) == 500
    assert Spend.observe(id, "m", 500, usd(700)) == 700
    assert spent(id) == 700
  end

  test "spend that could not be reported is not counted as reported" do
    missing = to_string(Matara.Ids.new_work_item_id())
    log = capture_log(fn -> assert Spend.observe(missing, "m", 100, usd(600)) == 100 end)
    assert log =~ "Could not report 500 nano of spend: :not_found"
  end

  test "a cost that is not in dollars or not a number changes nothing" do
    assert Spend.observe("wi_x", "m", 7, %{amount: 1.0, currency: "EUR"}) == 7
    assert Spend.observe("wi_x", "m", 7, nil) == 7
  end
end
