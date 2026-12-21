defmodule Matara.Runtime.EventHandlers.ClearedBlockersTest do
  use Matara.DataCase, async: true

  alias Matara.Access.Scope
  alias Matara.Runtime
  alias Matara.Runtime.Views.CurrentRun
  alias Matara.Work
  alias Matara.Work.Views.Blocker
  alias Matara.WorkSubscribers

  setup :assigned_work_order

  defp row(ctx), do: Repo.get(CurrentRun, ctx.root)

  defp settle(ctx), do: WorkSubscribers.run(ctx.subscribers)

  defp open_blockers(ctx), do: Repo.all(Blocker.open(where(Blocker, work_item_id: ^ctx.root)))

  describe "event_handler/0" do
    test "the Worker clears the Runtime's Blocker through Work, and the Runtime learns of it",
         ctx do
      {:ok, _} =
        Runtime.report_session(Scope.system(), ctx.root, %{
          "status" => "gave_up",
          "reason" => "stuck",
          "run" => 0
        })

      settle(ctx)
      [blocker] = open_blockers(ctx)

      assert {:ok, _, _version} =
               Work.clear_blocker(ctx.supplier, ctx.root, to_string(blocker.id), %{})

      assert {:error, {:rule, message}} =
               Work.clear_blocker(ctx.owner, ctx.root, to_string(blocker.id), %{})

      assert message == "Blocker #{blocker.id} is already cleared."

      settle(ctx)
      assert Repo.reload!(blocker).cleared_by == "runner:#{ctx.root}"
      assert %CurrentRun{blocker: nil, run: 1} = row(ctx)
    end

    test "the Worker raises and clears a Blocker of its own, which the Runtime ignores", ctx do
      attrs = %{"reason" => "needs_access", "detail" => "No key"}
      assert {:ok, _, version} = Work.raise_blocker(ctx.supplier, ctx.root, attrs)
      settle(ctx)
      assert [%Blocker{reason: "needs_access", detail: "No key"} = blocker] = open_blockers(ctx)

      assert {:ok, _, ^version} =
               Work.raise_blocker(
                 ctx.supplier,
                 ctx.root,
                 Map.put(attrs, "id", to_string(blocker.id))
               )

      assert {:error, {:forbidden, message}} =
               Work.raise_blocker(ctx.member, ctx.root, %{"reason" => "needs_access"})

      assert message == "Only the Worker of Work Item #{ctx.root} can raise a Blocker on it."

      assert {:error, {:forbidden, _}} =
               Work.clear_blocker(
                 stranger_scope(ctx.root),
                 ctx.root,
                 to_string(blocker.id),
                 %{}
               )

      assert {:ok, _, _version} =
               Work.clear_blocker(ctx.supplier, ctx.root, to_string(blocker.id), %{})

      settle(ctx)
      assert %Blocker{cleared_at: %DateTime{}} = Repo.reload!(blocker)
      assert row(ctx) == nil
    end
  end
end
