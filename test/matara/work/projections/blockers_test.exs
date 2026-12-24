defmodule Matara.Work.Projections.BlockersTest do
  use Matara.DataCase, async: true

  alias Matara.Work
  alias Matara.Work.Projections
  alias Matara.Work.Views.Blocker
  alias Matara.WorkSubscribers

  setup :assigned_work_order

  defp settle(ctx), do: WorkSubscribers.run(ctx.subscribers)

  defp open_blockers(ctx), do: Repo.all(Blocker.open(where(Blocker, work_item_id: ^ctx.root)))

  describe "projection/0" do
    test "tells the Work Order's followers once the Blockers view holds the change", ctx do
      order_id = to_string(ctx.work_order.id)
      :ok = Work.subscribe_history(ctx.supplier, order_id)

      {:ok, _, _version} =
        Work.raise_blocker(ctx.supplier, ctx.root, %{"reason" => "needs_access"})

      WorkSubscribers.run([Projections.Blockers.projection()])

      assert_receive {:work_order_history, ^order_id}
    end

    test "replaying the Blockers projection keeps when each was raised and cleared", ctx do
      {:ok, _, _version} =
        Work.raise_blocker(ctx.supplier, ctx.root, %{"reason" => "needs_access"})

      settle(ctx)
      [blocker] = open_blockers(ctx)

      {:ok, _, _version} =
        Work.clear_blocker(ctx.supplier, ctx.root, to_string(blocker.id), %{})

      settle(ctx)
      cleared = Repo.reload!(blocker)

      WorkSubscribers.run([Projections.Blockers.projection()])

      assert Repo.reload!(blocker) == cleared
    end
  end
end
