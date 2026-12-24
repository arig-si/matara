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
    test "tells who reads Blockers after one is raised and after it is cleared", ctx do
      Work.subscribe_work_item_blockers()
      id = ctx.root

      {:ok, _, _version} = Work.raise_blocker(ctx.supplier, id, %{"reason" => "needs_access"})
      refute_received {:work_item_blockers, ^id}
      settle(ctx)
      assert_received {:work_item_blockers, ^id}

      [blocker] = open_blockers(ctx)
      {:ok, _, _version} = Work.clear_blocker(ctx.supplier, id, to_string(blocker.id), %{})
      settle(ctx)
      assert_received {:work_item_blockers, ^id}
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
