defmodule Matara.RuntimeTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Runtime

  describe "approvals_waiting_by_work_order/1" do
    test "counts the waiting requests a user may answer per Work Order" do
      owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
      member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
      stranger = Accounts.scope_for_user(AcceptanceFixtures.user(:member))

      {:ok, work_order, _version} =
        submit_work_order(member, %{
          "floor_id" => floor_fixture().id,
          "title" => "Delivery",
          "request" => "Deliver",
          "budget_nano" => 100
        })

      root = to_string(work_order.root_work_item_id)
      worker_scope(root)
      approval_request_fixture(root)
      work_order_id = work_order.id

      assert [%{work_order_id: ^work_order_id, count: 1}] =
               Repo.all(Runtime.approvals_waiting_by_work_order(member))

      assert [%{count: 1}] = Repo.all(Runtime.approvals_waiting_by_work_order(owner))
      assert [] = Repo.all(Runtime.approvals_waiting_by_work_order(stranger))
    end
  end
end
