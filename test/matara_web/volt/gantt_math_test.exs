defmodule MataraWeb.Volt.GanttMathTest do
  use ExUnit.Case, async: false

  @moduletag timeout: 600_000

  @start DateTime.to_unix(~U[2026-12-02 10:00:00Z], :millisecond)
  @minute 60_000

  setup_all do
    outdir = Path.join(Mix.Project.build_path(), "gantt_math_test")
    on_exit(fn -> File.rm_rf!(outdir) end)

    {:ok, _} =
      Volt.Builder.build(
        entry: "test/support/js/gantt_math.js",
        outdir: outdir,
        name: "gantt_math",
        format: :iife,
        hash: false,
        minify: false,
        sourcemap: false,
        code_splitting: false,
        target: to_string(Volt.Config.build().target),
        mode: "production"
      )

    %{bundle: File.read!(Path.join(outdir, "gantt_math.js"))}
  end

  setup %{bundle: bundle} do
    {:ok, runtime} = QuickBEAM.start()
    {:ok, _} = QuickBEAM.eval(runtime, bundle)
    %{js: runtime}
  end

  describe "the timeline of a Work Order" do
    test "is orange up to now while a Work Item is open", ctx do
      assert %{"lanes" => [lane], "tasks" => [task], "gaps" => [], "now" => now} =
               chart(ctx, [item("root", turns: [{1, 2}, {3, nil}])], 5)

      assert %{
               "name" => "root",
               "detail" => "builder",
               "link" => %{"href" => "/orders/o1?item=root"}
             } = lane

      assert %{"status" => "doing", "start" => "2026-12-02T10:00:00.000", "end" => ^now} = task
      assert now == "2026-12-02T10:05:00.000"

      assert worked(task) == [
               {"2026-12-02T10:01:00.000", "2026-12-02T10:02:00.000"},
               {"2026-12-02T10:03:00.000", now}
             ]
    end

    test "is dark once a Work Item ended, and cuts its Turns there", ctx do
      ended = item("a", endedAt: at_ms(4), turns: [{1, nil}, {2, 6}, {5, 6}])
      assert %{"tasks" => [task]} = chart(ctx, [ended], 9)

      assert %{"status" => "done", "end" => "2026-12-02T10:04:00.000"} = task

      assert worked(task) == [
               {"2026-12-02T10:01:00.000", "2026-12-02T10:04:00.000"},
               {"2026-12-02T10:02:00.000", "2026-12-02T10:04:00.000"}
             ]
    end

    test "ends with the last Work Item once the Work Order ended", ctx do
      items = [item("a", endedAt: at_ms(8)), item("b", parentId: "a", endedAt: at_ms(4))]
      chart = chart(ctx, items, nil)

      refute chart["now"]

      assert ["2026-12-02T10:08:00.000", "2026-12-02T10:04:00.000"] =
               Enum.map(chart["tasks"], & &1["end"])
    end

    test "puts a Work Item under the one that created it", ctx do
      items = [
        item("root", []),
        item("a", parentId: "root"),
        item("b", parentId: "root"),
        item("c", parentId: "a")
      ]

      assert [%{"id" => "root", "rows" => [a, b]}] = chart(ctx, items, 5)["lanes"]
      assert %{"id" => "a", "rows" => [%{"id" => "c", "rows" => []}]} = a
      assert %{"id" => "b", "rows" => []} = b
    end

    test "folds a stretch of 10 minutes without a Turn and no shorter one", ctx do
      items = [item("a", turns: [{0, 5}]), item("b", turns: [{2, 3}, {15, 20}])]

      assert [
               %{
                 "start" => "2026-12-02T10:05:00.000",
                 "end" => "2026-12-02T10:15:00.000",
                 "reason" => ""
               }
             ] = chart(ctx, items, 29)["gaps"]

      almost = item("a", turns: [{0, 5}, {15 - 1 / @minute, 20}])
      assert chart(ctx, [almost], 20)["gaps"] == []
    end

    test "folds the time before the first Turn and after the last", ctx do
      assert [
               %{"start" => "2026-12-02T10:00:00.000", "end" => "2026-12-02T10:20:00.000"},
               %{"start" => "2026-12-02T10:25:00.000", "end" => "2026-12-02T11:00:00.000"}
             ] = chart(ctx, [item("a", turns: [{20, 25}])], 60)["gaps"]
    end
  end

  describe "the scale of a timeline" do
    test "is the finest of 1, 2 and 5 minutes at which the Work Order fits", ctx do
      slot = fn minutes ->
        chart(ctx, [item("a", turns: [{0, nil}])], minutes)["slotMinutes"]
      end

      assert slot.(1 / @minute) == 1
      assert slot.(4.5) == 1
      assert slot.(5) == 2
      assert slot.(9) == 2
      assert slot.(10) == 5
      assert slot.(600) == 5
    end

    test "counts from the tick the Work Order starts in", ctx do
      late = item("a", createdAt: at_ms(0.9), turns: [{0.9, nil}])
      assert chart(ctx, [late], 4.5)["slotMinutes"] == 1
      assert chart(ctx, [late], 5)["slotMinutes"] == 2
    end

    test "counts a fold as one slot", ctx do
      folded = item("a", turns: [{0, 1}, {60, nil}])
      assert chart(ctx, [folded], 62)["slotMinutes"] == 1
      assert chart(ctx, [folded], 63)["slotMinutes"] == 2
    end
  end

  describe "the Gantt layout" do
    test "is one tick wide and has no rows when empty", ctx do
      assert %{"lanes" => [], "tasks" => [], "width" => 100, "height" => 0} = layout(ctx, [])
    end

    test "gives a task with no length the smallest bar", ctx do
      assert %{"tasks" => [%{"x" => 3, "width" => 6}]} = layout(ctx, [task("a", 0, 0)])
    end

    test "places time at 20px a minute", ctx do
      assert %{"tasks" => [first, second], "width" => 400} =
               layout(ctx, [task("a", 0, 5), task("b", 12, 20)])

      assert %{"x" => 3, "width" => 94} = first
      assert %{"x" => 243, "width" => 154} = second
    end

    test "draws folded time at a fixed width", ctx do
      tasks = [task("a", 0, 5), task("b", 20, 25)]

      assert %{"tasks" => [_, second], "gaps" => [gap], "width" => 272} =
               layout(ctx, tasks, gaps: [{5, 20}])

      assert %{"x" => 100, "width" => 72, "duration" => "15 min"} = gap
      assert %{"x" => 175, "width" => 94} = second
    end

    test "draws a bar across a fold, with its segments placed by time", ctx do
      segments = [segment("working", 0, 5), segment("working", 20, 25)]
      tasks = [Map.put(task("a", 0, 25), :segments, segments)]

      assert %{"tasks" => [%{"x" => 3, "width" => 266, "segments" => [first, second]}]} =
               layout(ctx, tasks, gaps: [{5, 20}])

      assert %{"x" => 0, "width" => 97} = first
      assert %{"x" => 169, "width" => 97} = second
    end

    test "has no ticks inside folded time", ctx do
      tasks = [task("a", 0, 5), task("b", 20, 25)]

      assert %{"ticks" => ticks, "lines" => [0, 172]} = layout(ctx, tasks, gaps: [{5, 20}])
      assert [%{"x" => 0, "label" => "10:00"}, %{"x" => 172, "label" => "10:20"}] = ticks
    end

    test "names the new day on its first tick and in the header", ctx do
      midnight = 14 * 60

      assert %{"ticks" => ticks, "days" => days} =
               layout(ctx, [task("a", midnight - 5, midnight + 5)])

      assert ["23:55", "Dec 3 00:00"] = Enum.map(ticks, & &1["label"])
      assert ["Wed, Dec 2", "Thu, Dec 3"] = Enum.map(days, & &1["label"])
    end

    test "joins working segments less than a pixel apart", ctx do
      segments = [
        segment("working", 0, 5),
        segment("working", 5 + 1 / 30, 10),
        segment("on-hold", 10, 11),
        segment("working", 11, 15)
      ]

      assert %{"tasks" => [%{"segments" => placed}]} =
               layout(ctx, [Map.put(task("a", 0, 15), :segments, segments)])

      joined = call(ctx, "joinWorking", [placed])
      assert [{0, 197}, {217, 77}] = Enum.map(joined, &{round(&1["x"]), round(&1["width"])})
    end

    test "draws the rows of a lane under it, one level deeper", ctx do
      lanes = [
        %{id: "a", name: "A", rows: [%{id: "b", name: "B", rows: [%{id: "c", name: "C"}]}]},
        %{id: "d", name: "D"}
      ]

      tasks = [task("deep", 0, 5, "c"), task("last", 0, 5, "d")]

      assert %{"lanes" => placed, "tasks" => [%{"y" => 95}, %{"y" => 139}], "height" => 176} =
               layout(ctx, tasks, lanes: lanes)

      assert [{"a", 0, 0}, {"b", 1, 44}, {"c", 2, 88}, {"d", 0, 132}] =
               Enum.map(placed, &{&1["lane"]["id"], &1["depth"], &1["y"]})
    end
  end

  defp at_ms(minutes), do: @start + round(minutes * @minute)

  defp iso(minutes),
    do: minutes |> at_ms() |> DateTime.from_unix!(:millisecond) |> DateTime.to_iso8601()

  defp item(id, attrs) do
    {turns, attrs} = Keyword.pop(attrs, :turns, [])

    Map.merge(
      %{
        id: id,
        parentId: nil,
        title: id,
        station: "builder",
        createdAt: @start,
        endedAt: nil,
        turns: for({from, to} <- turns, do: %{from: at_ms(from), to: to && at_ms(to)})
      },
      Map.new(attrs)
    )
  end

  defp chart(ctx, items, now), do: call(ctx, "chart", [%{now: now && at_ms(now), items: items}])

  defp worked(task), do: for(s <- task["segments"], do: {s["start"], s["end"]})

  defp task(id, from, to, lane \\ "lane"),
    do: %{id: id, laneId: lane, name: id, start: iso(from), end: iso(to)}

  defp segment(kind, from, to), do: %{kind: kind, start: iso(from), end: iso(to)}

  defp gap(from, to), do: %{start: iso(from), end: iso(to), reason: "nothing running"}

  defp lanes([]), do: []
  defp lanes(_tasks), do: [%{id: "lane", name: "Lane"}]

  defp layout(ctx, tasks, opts \\ []) do
    gaps = for {from, to} <- Keyword.get(opts, :gaps, []), do: gap(from, to)
    call(ctx, "layout", [Keyword.get(opts, :lanes, lanes(tasks)), tasks, nil, gaps])
  end

  defp call(ctx, name, args) do
    args = args |> JSON.encode!() |> JSON.decode!()
    {:ok, json} = QuickBEAM.call(ctx.js, name, args)
    JSON.decode!(json)
  end
end
