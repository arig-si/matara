defmodule Matara.WorkTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Work

  describe "floor_has_work_orders?/1" do
    test "tells whether a Floor has Work Orders" do
      member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
      floor = floor_fixture("Work waiting")
      other_floor = floor_fixture("Empty")

      {:ok, _work_order, _version} =
        Work.submit_work_order(member, %{
          "floor_id" => floor.id,
          "title" => "Delivery",
          "request" => "Deliver",
          "budget_nano" => 100
        })

      assert Work.floor_has_work_orders?(floor.id)
      refute Work.floor_has_work_orders?(other_floor.id)
    end
  end
end
