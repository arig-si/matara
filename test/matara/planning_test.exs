defmodule Matara.PlanningTest do
  use Matara.DataCase, async: true

  alias Matara.Planning
  alias Matara.Work

  setup :assigned_work_order

  defp in_work(ctx) do
    {:ok, _, _version} = commit_work_item(ctx.supplier, ctx.root, %{"understanding" => "Ready"})
    :ok
  end

  defp work_item(ctx) do
    {:ok, work_item} = Work.fetch_work_item(ctx.root)
    work_item
  end

  defp upsert(ctx, parts),
    do: Planning.upsert_work_plan(ctx.supplier, work_item(ctx), %{"parts" => parts})

  defp parts(ctx) do
    {:ok, work_plan} = Planning.fetch_work_plan(ctx.supplier, work_item(ctx))
    work_plan.parts
  end

  defp refusal(ctx, parts) do
    {:error, changeset} = upsert(ctx, parts)
    errors_on(changeset).parts
  end

  defp after_next_read(run) do
    test = self()

    :telemetry.attach(
      inspect(test),
      [:matara, :repo, :query],
      fn _event, _measurements, query, _config ->
        if self() == test and query.source == "planning_work_plans" do
          :telemetry.detach(inspect(test))
          run.()
        end
      end,
      nil
    )
  end

  defp keys(ctx), do: Enum.map(parts(ctx), & &1.key)

  defp summary(parts), do: Enum.map(parts, &{&1.key, &1.title, &1.state, &1.depends_on})

  defp part(key, depends_on \\ []),
    do: %{"key" => key, "title" => "Title of #{key}", "depends_on" => depends_on}

  defp check(scope, ctx), do: Planning.check_all_work_parts_ended(scope, work_item(ctx))

  describe "upsert_work_plan/3" do
    test "creates parts and changes only the fields given", ctx do
      assert parts(ctx) == []

      {:ok, _} =
        upsert(ctx, [
          %{"key" => "core", "title" => "Prove the core idea"},
          %{"key" => "build", "title" => "Build on it", "depends_on" => ["core"]}
        ])

      {:ok, %{parts: answer}} =
        upsert(ctx, [
          %{"key" => "core", "state" => "done"},
          %{"key" => "assemble", "title" => "Assemble it", "state" => "started"}
        ])

      assert summary(answer) == [
               {"core", "Prove the core idea", :done, []},
               {"build", "Build on it", :planned, ["core"]},
               {"assemble", "Assemble it", :started, []}
             ]

      assert summary(parts(ctx)) == summary(answer)
    end

    test "keeps the order the parts were given in where no part waits for a later one", ctx do
      keys = for n <- 100..1//-1, do: "part-#{n}"
      {:ok, _} = upsert(ctx, Enum.map(keys, &part/1))

      assert keys(ctx) == keys
    end

    test "puts each part after the ones it depends on", ctx do
      {:ok, _} = upsert(ctx, [part("release", ["build"]), part("build", ["core"]), part("core")])
      assert keys(ctx) == ~w(core build release)

      {:ok, %{parts: answer}} =
        upsert(ctx, [part("docs"), %{"key" => "release", "depends_on" => ["build", "docs"]}])

      assert Enum.map(answer, & &1.key) == ~w(core build docs release)
      assert keys(ctx) == ~w(core build docs release)
    end

    test "records when a part started and ended", ctx do
      {:ok, %{parts: [part]}} = upsert(ctx, [%{"key" => "core", "title" => "Core"}])
      assert %{started_at: nil, ended_at: nil, inserted_at: %DateTime{}} = part

      {:ok, %{parts: [part]}} = upsert(ctx, [%{"key" => "core", "state" => "started"}])
      assert %{started_at: %DateTime{} = started_at, ended_at: nil} = part

      {:ok, %{parts: [part]}} = upsert(ctx, [%{"key" => "core", "state" => "done"}])
      assert %{started_at: ^started_at, ended_at: %DateTime{}} = part

      {:ok, %{parts: [part]}} = upsert(ctx, [%{"key" => "core", "state" => "started"}])
      assert %{started_at: ^started_at, ended_at: nil} = part
    end

    test "leaves the start of a part that was never started empty", ctx do
      part = %{"key" => "core", "title" => "Core", "state" => "cancelled"}

      assert {:ok, %{parts: [%{started_at: nil, ended_at: %DateTime{}}]}} = upsert(ctx, [part])
    end

    test "keeps the Work Order of the Work Item", ctx do
      {:ok, work_plan} = upsert(ctx, [part("core")])

      assert work_plan.work_order_id == ctx.work_order.id
    end

    test "saves nothing of a call it refuses", ctx do
      assert refusal(ctx, [part("core"), %{"key" => "build"}]) == [
               %{},
               %{title: ["can't be blank"]}
             ]

      assert parts(ctx) == []
    end

    test "refuses a key given twice", ctx do
      assert refusal(ctx, [part("core"), part("core")]) == ["Work Part core is given twice."]
    end

    test "refuses a dependency on a key the Work Plan does not have", ctx do
      {:ok, _} = upsert(ctx, [part("build")])

      assert refusal(ctx, [part("build", ["core"])]) == [
               "Work Part build cannot depend on core: your Work Item has no Work Part with that key."
             ]

      assert [%{depends_on: []}] = parts(ctx)
    end

    test "refuses a loop and names only the parts in it", ctx do
      {:ok, _} = upsert(ctx, [part("idea"), part("core", ["idea"]), part("build", ["core"])])

      for {parts, loop} <- [
            {[part("core", ["core"])], "core -> core"},
            {[part("core", ["build"])], "core -> build -> core"},
            {[
               part("release", ["check"]),
               part("check", ["docs"]),
               part("docs", ["idea", "check"])
             ], "check -> docs -> check"}
          ] do
        assert refusal(ctx, parts) == [
                 "Work Parts cannot depend on each other in a loop: #{loop}."
               ]
      end

      assert keys(ctx) == ~w(idea core build)
    end

    test "names the part and the field it refuses", ctx do
      {:ok, _} = upsert(ctx, [part("idea")])

      assert [%{}, first, second | _] =
               refusal(ctx, [
                 part("core"),
                 %{
                   "title" => String.duplicate("a", 1_001),
                   "state" => "finished",
                   "depends_on" => "core"
                 },
                 %{"key" => String.duplicate("a", 65), "title" => ""}
               ])

      assert Enum.sort(Map.keys(first)) == ~w(depends_on key state title)a
      assert Enum.sort(Map.keys(second)) == ~w(key title)a
      assert refusal(ctx, [nil]) == ["is invalid"]
      assert refusal(ctx, "core") == ["is invalid"]
    end

    test "keeps at most 100 parts", ctx do
      {:ok, _} = upsert(ctx, for(n <- 1..100, do: part("part-#{n}")))

      assert refusal(ctx, [part("one-more")]) == ["should have at most 100 item(s)"]
      assert {:ok, _} = upsert(ctx, [%{"key" => "part-1", "state" => "done"}])
    end

    test "refuses a call when another one created or changed the Work Plan meanwhile", ctx do
      for {key, kept} <- [{"core", ~w(core)}, {"build", ~w(core build)}] do
        after_next_read(fn -> {:ok, _} = upsert(ctx, [part(key)]) end)

        assert refusal(ctx, [part("late")]) == [
                 "Another call changed your Work Plan at the same time, so nothing of this one was saved. Call upsert_work_plan again."
               ]

        assert keys(ctx) == kept
      end
    end

    test "is refused in review and possible again after a rejection", ctx do
      in_work(ctx)
      {:ok, _} = upsert(ctx, [%{"key" => "core", "title" => "Core", "state" => "done"}])
      {:ok, _, _version} = return_work_item(ctx.supplier, ctx.root, %{"result" => "Delivered"})
      reopen = [%{"key" => "core", "state" => "started"}]

      assert upsert(ctx, reopen) ==
               {:error,
                {:rule,
                 "Work Item #{ctx.root} is in_review. You can only upsert_work_plan while it is in_handoff or pushed_back or in_work."}}

      {:ok, _, _version} = reject_work_item(ctx.member, ctx.root, %{"reason" => "Again"})
      assert {:ok, %{parts: [%{state: :started}]}} = upsert(ctx, reopen)
    end
  end

  test "Work Parts stay as they are after the Work Item is cancelled", ctx do
    {:ok, _} = upsert(ctx, [part("core")])
    {:ok, _, _version} = cancel_work_item(ctx.member, ctx.root, %{})

    assert [%{key: "core", state: :planned}] = parts(ctx)
  end

  test "a Work Plan is for the Worker of the Work Item only", ctx do
    for scope <- [ctx.member, ctx.owner, stranger_scope(ctx.root)] do
      assert Planning.fetch_work_plan(scope, work_item(ctx)) ==
               {:error,
                {:forbidden, "Only the Worker of Work Item #{ctx.root} can read its Work Plan."}}

      assert Planning.upsert_work_plan(scope, work_item(ctx), %{"parts" => []}) ==
               {:error,
                {:forbidden, "Only the Worker of Work Item #{ctx.root} can change its Work Plan."}}
    end
  end

  describe "check_all_work_parts_ended/2" do
    test "names the parts that are planned or started", ctx do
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
                 "Work Parts core, build and release are not done or cancelled. Update them with upsert_work_plan, then call return_result again."}}

      {:ok, _} =
        upsert(ctx, [
          %{"key" => "core", "state" => "done"},
          %{"key" => "build", "state" => "cancelled"}
        ])

      assert check(ctx.supplier, ctx) ==
               {:error,
                {:rule,
                 "Work Part release is not done or cancelled. Update it with upsert_work_plan, then call return_result again."}}

      {:ok, _} = upsert(ctx, [%{"key" => "release", "state" => "done"}])
      assert check(ctx.supplier, ctx) == :ok
    end

    test "is for the Worker of the Work Item only", ctx do
      assert check(ctx.member, ctx) ==
               {:error,
                {:forbidden, "Only the Worker of Work Item #{ctx.root} can read its Work Plan."}}
    end
  end
end
