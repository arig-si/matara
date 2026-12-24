defmodule Matara.PlanningTest do
  use Matara.DataCase, async: true

  alias Matara.Planning
  alias Matara.Planning.WorkPart

  setup :assigned_work_order

  defp in_work(ctx) do
    {:ok, _, _version} = commit_work_item(ctx.supplier, ctx.root, %{"understanding" => "Ready"})
    :ok
  end

  defp upsert(ctx, parts),
    do: Planning.upsert_work_parts(ctx.supplier, ctx.root, %{"parts" => parts})

  defp list(ctx) do
    {:ok, work_parts} = Planning.list_work_parts(ctx.supplier, ctx.root)
    work_parts
  end

  defp summary(work_parts), do: Enum.map(work_parts, &{&1.key, &1.title, &1.state, &1.depends_on})

  defp check(scope, ctx), do: Planning.check_work_parts_done_or_cancelled(scope, ctx.root)

  describe "upsert_work_parts/3" do
    test "creates parts and changes only the fields given", ctx do
      assert list(ctx) == []

      {:ok, _} =
        upsert(ctx, [
          %{"key" => "core", "title" => "Prove the core idea"},
          %{"key" => "build", "title" => "Build on it", "depends_on" => ["core"]}
        ])

      {:ok, answer} =
        upsert(ctx, [
          %{"key" => "core", "state" => "done"},
          %{"key" => "assemble", "title" => "Assemble it", "state" => "started"}
        ])

      assert summary(answer) == [
               {"core", "Prove the core idea", :done, []},
               {"build", "Build on it", :planned, ["core"]},
               {"assemble", "Assemble it", :started, []}
             ]

      assert list(ctx) == answer
    end

    test "keeps the parts of one call in the order they were given", ctx do
      keys = for n <- 100..1//-1, do: "part-#{n}"
      {:ok, _} = upsert(ctx, for(key <- keys, do: %{"key" => key, "title" => key}))

      assert Enum.map(list(ctx), & &1.key) == keys
    end

    test "records when a part started and ended", ctx do
      {:ok, [part]} = upsert(ctx, [%{"key" => "core", "title" => "Core"}])
      assert %{started_at: nil, ended_at: nil, inserted_at: %DateTime{}} = part

      {:ok, [part]} = upsert(ctx, [%{"key" => "core", "state" => "started"}])
      assert %{started_at: %DateTime{} = started_at, ended_at: nil} = part

      {:ok, [part]} = upsert(ctx, [%{"key" => "core", "state" => "done"}])
      assert %{started_at: ^started_at, ended_at: %DateTime{}} = part

      {:ok, [part]} = upsert(ctx, [%{"key" => "core", "state" => "started"}])
      assert %{started_at: ^started_at, ended_at: nil} = part
    end

    test "leaves the start of a part that was never started empty", ctx do
      part = %{"key" => "core", "title" => "Core", "state" => "cancelled"}

      assert {:ok, [%{started_at: nil, ended_at: %DateTime{}}]} = upsert(ctx, [part])
    end

    test "saves nothing of a call it refuses", ctx do
      core = %{"key" => "core", "title" => "Core"}

      assert upsert(ctx, [core, %{"key" => "build"}]) ==
               {:error, {:rule, "Work Part build is new, so it needs a title."}}

      assert {:error, {:rule, _}} = upsert(ctx, [Map.put(core, "depends_on", ["idea"])])
      assert list(ctx) == []
    end

    test "checks dependencies against the parts it already has", ctx do
      {:ok, _} = upsert(ctx, [%{"key" => "core", "title" => "Core"}])

      {:ok, _} =
        upsert(ctx, [%{"key" => "build", "title" => "Build", "depends_on" => ["core"]}])

      assert upsert(ctx, [%{"key" => "core", "depends_on" => ["build"]}]) ==
               {:error,
                {:rule,
                 "Work Parts cannot depend on each other in a loop: core -> build -> core."}}
    end

    test "names the part and the field it refuses", ctx do
      core = %{"key" => "core", "title" => "Core"}

      for {part, paths} <- [
            {%{
               "title" => String.duplicate("a", 1_001),
               "state" => "finished",
               "depends_on" => "core"
             }, ~w(parts[1].depends_on parts[1].key parts[1].state parts[1].title)},
            {%{"key" => String.duplicate("a", 65), "title" => ""},
             ~w(parts[1].key parts[1].title)},
            {%{"key" => "build", "title" => "Build", "depends_on" => [nil]},
             ~w(parts[1].depends_on)},
            {nil, ~w(parts[1].key parts[1].title)}
          ] do
        assert {:error, %{errors: errors}} = upsert(ctx, [core, part])
        assert errors |> Enum.map(fn {_, {_, opts}} -> opts[:path] end) |> Enum.sort() == paths
      end
    end

    test "takes at most 100 parts", ctx do
      parts = for n <- 1..101, do: %{"key" => "part-#{n}", "title" => "Part #{n}"}

      assert {:error, %{errors: [parts: _]}} = upsert(ctx, parts)
      assert {:error, %{errors: [parts: _]}} = upsert(ctx, nil)
    end

    test "is refused in review and possible again after a rejection", ctx do
      in_work(ctx)
      {:ok, _} = upsert(ctx, [%{"key" => "core", "title" => "Core", "state" => "done"}])
      {:ok, _, _version} = return_work_item(ctx.supplier, ctx.root, %{"result" => "Delivered"})
      reopen = [%{"key" => "core", "state" => "started"}]

      assert upsert(ctx, reopen) ==
               {:error,
                {:rule,
                 "Work Item #{ctx.root} is in_review. You can only upsert_work_parts while it is in_handoff or pushed_back or in_work."}}

      {:ok, _, _version} = reject_work_item(ctx.member, ctx.root, %{"reason" => "Again"})
      assert {:ok, [%{state: :started}]} = upsert(ctx, reopen)
    end
  end

  test "Work Parts stay as they are after the Work Item is cancelled", ctx do
    {:ok, work_parts} = upsert(ctx, [%{"key" => "core", "title" => "Core"}])
    {:ok, _, _version} = cancel_work_item(ctx.member, ctx.root, %{})

    assert list(ctx) == work_parts
  end

  test "Work Parts are for the Worker of the Work Item only", ctx do
    for scope <- [ctx.member, ctx.owner, stranger_scope(ctx.root)] do
      assert Planning.list_work_parts(scope, ctx.root) ==
               {:error,
                {:forbidden,
                 "Only the Worker of Work Item #{ctx.root} can list the Work Parts of it."}}

      assert Planning.upsert_work_parts(scope, ctx.root, %{"parts" => []}) ==
               {:error,
                {:forbidden,
                 "Only the Worker of Work Item #{ctx.root} can change the Work Parts of it."}}
    end
  end

  describe "check_work_parts_done_or_cancelled/2" do
    test "names the parts that are planned or started", ctx do
      in_work(ctx)
      assert check(ctx.supplier, ctx) == :ok

      {:ok, _} =
        upsert(ctx, [
          %{"key" => "core", "title" => "Core", "state" => "started"},
          %{"key" => "build", "title" => "Build"},
          %{"key" => "docs", "title" => "Docs", "state" => "done"},
          %{"key" => "release", "title" => "Release"}
        ])

      assert check(ctx.supplier, ctx) ==
               {:error,
                {:rule,
                 "Work Parts core, build and release are not done or cancelled. Update them with upsert_work_parts, then call return_result again."}}

      {:ok, _} =
        upsert(ctx, [
          %{"key" => "core", "state" => "done"},
          %{"key" => "build", "state" => "cancelled"}
        ])

      assert check(ctx.supplier, ctx) ==
               {:error,
                {:rule,
                 "Work Part release is not done or cancelled. Update it with upsert_work_parts, then call return_result again."}}

      {:ok, _} = upsert(ctx, [%{"key" => "release", "state" => "done"}])
      assert check(ctx.supplier, ctx) == :ok
    end

    test "leaves anyone else, and a Work Item that is not in work, to Work", ctx do
      {:ok, _} = upsert(ctx, [%{"key" => "core", "title" => "Core"}])
      assert check(ctx.supplier, ctx) == :ok

      in_work(ctx)
      assert {:error, {:rule, _}} = check(ctx.supplier, ctx)
      assert check(ctx.member, ctx) == :ok

      assert Planning.check_work_parts_done_or_cancelled(ctx.supplier, missing_work_item_id()) ==
               :ok
    end
  end

  describe "WorkPart.check_dependencies/1" do
    defp part(key, depends_on), do: %WorkPart{key: key, depends_on: depends_on}

    test "allows parts that depend on earlier, later and several parts" do
      assert :ok =
               WorkPart.check_dependencies([
                 part("release", ["build", "docs"]),
                 part("build", ["core"]),
                 part("docs", ["core"]),
                 part("core", [])
               ])
    end

    test "refuses a key the Work Item does not have" do
      assert WorkPart.check_dependencies([part("build", ["core"])]) ==
               {:error,
                {:rule,
                 "Work Part build cannot depend on core: your Work Item has no Work Part with that key."}}
    end

    test "refuses a loop and names only the parts in it" do
      for {parts, loop} <- [
            {[part("core", ["core"])], "core -> core"},
            {[part("core", ["build"]), part("build", ["core"])], "core -> build -> core"},
            {[
               part("release", ["build"]),
               part("build", ["docs"]),
               part("docs", ["idea", "build"]),
               part("idea", [])
             ], "build -> docs -> build"}
          ] do
        assert WorkPart.check_dependencies(parts) ==
                 {:error, {:rule, "Work Parts cannot depend on each other in a loop: #{loop}."}}
      end
    end
  end
end
