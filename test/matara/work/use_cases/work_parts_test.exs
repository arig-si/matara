defmodule Matara.Work.UseCases.WorkPartsTest do
  use Matara.DataCase, async: true

  alias Matara.Work
  alias Matara.WorkSubscribers

  setup :assigned_work_order

  setup ctx do
    {:ok, _, _version} = commit_work_item(ctx.supplier, ctx.root, %{"understanding" => "Ready"})
    :ok
  end

  defp upsert(ctx, parts), do: Work.upsert_work_parts(ctx.supplier, ctx.root, %{"parts" => parts})

  defp list(ctx) do
    WorkSubscribers.run(ctx.subscribers)
    {:ok, parts} = Work.list_work_parts(ctx.supplier, ctx.root)
    Enum.map(parts, &{&1.key, &1.title, &1.state, &1.depends_on})
  end

  test "keeps the parts of a Work Item in the order they were created", ctx do
    assert list(ctx) == []

    {:ok, _, _version} =
      upsert(ctx, [
        %{"key" => "core", "title" => "Prove the core idea"},
        %{"key" => "build", "title" => "Build on it", "depends_on" => ["core"]}
      ])

    {:ok, _, _version} =
      upsert(ctx, [
        %{"key" => "core", "state" => "done"},
        %{"key" => "assemble", "title" => "Assemble it", "state" => "started"}
      ])

    assert list(ctx) == [
             {"core", "Prove the core idea", "done", []},
             {"build", "Build on it", "planned", ["core"]},
             {"assemble", "Assemble it", "started", []}
           ]
  end

  test "records no part of a call that is refused", ctx do
    assert {:error, {:rule, _}} =
             upsert(ctx, [%{"key" => "core", "title" => "Core"}, %{"key" => "build"}])

    assert list(ctx) == []
  end

  test "stay closed while the Work Item is in review and can change after a rejection", ctx do
    {:ok, _, _version} = upsert(ctx, [%{"key" => "core", "title" => "Core"}])
    result = %{"result" => "Delivered"}
    assert {:error, {:rule, _}} = return_work_item(ctx.supplier, ctx.root, result)

    {:ok, _, _version} = upsert(ctx, [%{"key" => "core", "state" => "done"}])
    {:ok, _, _version} = return_work_item(ctx.supplier, ctx.root, result)

    reopen = [%{"key" => "core", "state" => "started"}]
    assert {:error, {:rule, _}} = upsert(ctx, reopen)

    {:ok, _, _version} = reject_work_item(ctx.member, ctx.root, %{"reason" => "Again"})
    assert {:ok, _, _version} = upsert(ctx, reopen)
  end

  test "stay as they are after the Work Item is cancelled", ctx do
    {:ok, _, _version} = upsert(ctx, [%{"key" => "core", "title" => "Core"}])
    {:ok, _, _version} = cancel_work_item(ctx.member, ctx.root, %{})

    assert list(ctx) == [{"core", "Core", "planned", []}]
  end

  test "are for the Worker of the Work Item only", ctx do
    for scope <- [ctx.member, ctx.owner, stranger_scope(ctx.root)] do
      assert {:error, {:forbidden, "Only the Worker of Work Item " <> _}} =
               Work.list_work_parts(scope, ctx.root)

      assert {:error, {:forbidden, "Only the Worker of Work Item " <> _}} =
               Work.upsert_work_parts(scope, ctx.root, %{"parts" => []})
    end
  end
end
