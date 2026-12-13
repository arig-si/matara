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
    test "is empty without Work Items", ctx do
      assert %{"lanes" => [], "tasks" => [], "gaps" => []} = chart(ctx, [])
    end

    test "has a lane and a bar for a single Work Item", ctx do
      root = item("root", root: true, station: "builder", working: [{0, nil}])

      assert %{"lanes" => [lane], "tasks" => [task], "gaps" => [], "now" => now} =
               chart(ctx, [root], now: 5)

      assert %{"name" => "builder", "link" => %{"href" => "/orders/o1?item=root"}} = lane
      assert %{"start" => "2026-12-02T10:00:00.000", "end" => "2026-12-02T10:05:00.000"} = task
      assert now == "2026-12-02T10:05:00.000"
    end

    test "folds a quiet stretch of 10 minutes and no shorter one", ctx do
      assert [%{"start" => "2026-12-02T10:05:00.000", "end" => "2026-12-02T10:15:00.000"}] =
               chart(ctx, [item("a", blocks: [{0, 5}, {15, 20}])], now: 20)["gaps"]

      almost = item("a", blocks: [{0, 5}, {15 - 1 / @minute, 20}])
      assert chart(ctx, [almost], now: 20)["gaps"] == []
    end

    test "names what a folded stretch waited for", ctx do
      items = [item("root", root: true), item("a", blocks: [{0, 5}, {60, 65}])]

      reason = fn state ->
        [gap] = chart(ctx, items, now: 65, root_states: [{state, 0, nil}])["gaps"]
        gap["reason"]
      end

      assert reason.("in_handoff") == "waiting for the Floor to commit"
      assert reason.("paused") == "paused, out of budget"
      assert reason.("in_work") == "nothing running"
    end

    test "counts work only while the Work Item is in work", ctx do
      worked = fn in_work ->
        root = item("root", root: true, inWork: in_work, working: [{0, nil}])

        for %{"segments" => segments} <- chart(ctx, [root], now: 30)["tasks"],
            %{"kind" => "working"} = s <- segments,
            do: {s["start"], s["end"]}
      end

      assert worked.(nil) == [{"2026-12-02T10:00:00.000", "2026-12-02T10:30:00.000"}]

      assert worked.(intervals([{10, 20}])) ==
               [{"2026-12-02T10:10:00.000", "2026-12-02T10:20:00.000"}]

      assert worked.([]) == []
    end

    test "gives a Work Item with only blocked time a bar over that time", ctx do
      assert [%{"start" => "2026-12-02T10:02:00.000", "end" => "2026-12-02T10:04:00.000"}] =
               chart(ctx, [item("a", blocks: [{2, 4}])], now: 30)["tasks"]
    end

    test "has no bar for a Work Item that never ran and has not ended", ctx do
      assert chart(ctx, [item("a", [])], now: 5)["tasks"] == []
      assert [_] = chart(ctx, [item("a", endedAt: at_ms(1))])["tasks"]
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

    test "reads the time at a position, stepping over folded time", ctx do
      tasks = [task("a", 0, 5), task("b", 20, 25)]
      gaps = [gap(5, 20)]

      assert time_at(ctx, tasks, gaps, 40, "start") == "10:02"
      assert time_at(ctx, tasks, gaps, 136, "start") == "10:20"
      assert time_at(ctx, tasks, gaps, 136, "end") == "10:05"
    end
  end

  describe "scrolling a narrow window through time" do
    test "moves one unit of time for each pixel scrolled", ctx do
      for scrolled <- [0, 1, 500, 1725] do
        assert %{"length" => 1725, "start" => start, "back" => back, "rowsOffset" => 0} =
                 scroll(ctx, 2000, 0, scrolled)

        assert_in_delta start, scrolled, 0.001
        assert_in_delta back, scrolled, 0.001
      end
    end

    test "stops at both ends", ctx do
      assert %{"start" => 0, "rowsOffset" => 0} = scroll(ctx, 2000, 100, -50)
      assert %{"start" => 1725, "rowsOffset" => 100} = scroll(ctx, 2000, 100, 9000)
    end

    test "pans rows that do not fit over the same scroll as the time", ctx do
      assert %{"length" => 1725, "rowsOffset" => 50} = scroll(ctx, 2000, 100, 862.5)
    end

    test "scrolls far enough for every row when the time span is short", ctx do
      assert %{"length" => 400, "start" => 50, "rowsOffset" => 200} = scroll(ctx, 375, 400, 200)
    end

    test "has nothing to scroll when the time and the rows fit", ctx do
      assert %{"length" => 0, "start" => 0, "rowsOffset" => 0} = scroll(ctx, 100, 0, 10)
    end
  end

  defp scroll(ctx, total, overflow, scrolled),
    do: call(ctx, "scroll", [total, overflow, scrolled])

  defp at_ms(minutes), do: @start + round(minutes * @minute)

  defp iso(minutes),
    do: minutes |> at_ms() |> DateTime.from_unix!(:millisecond) |> DateTime.to_iso8601()

  defp intervals(spans),
    do: for({from, to} <- spans, do: %{from: at_ms(from), to: to && at_ms(to)})

  defp item(id, attrs) do
    {working, attrs} = Keyword.pop(attrs, :working, [])
    {blocks, attrs} = Keyword.pop(attrs, :blocks, [])

    Map.merge(
      %{
        id: id,
        title: id,
        station: nil,
        root: false,
        blocked: false,
        startedAt: @start,
        endedAt: nil,
        pausedAt: nil,
        blockedAt: nil,
        inWork: nil,
        working: intervals(working),
        needsYou: [],
        blocks: intervals(blocks)
      },
      Map.new(attrs)
    )
  end

  defp chart(ctx, items, opts \\ []) do
    states = Keyword.get(opts, :root_states, [])

    timeline = %{
      startedAt: @start,
      now: opts[:now] && at_ms(opts[:now]),
      rootStates:
        for(
          {state, from, to} <- states,
          do: %{state: state, from: at_ms(from), to: to && at_ms(to)}
        ),
      items: items
    }

    call(ctx, "chart", [timeline])
  end

  defp task(id, from, to), do: %{id: id, laneId: "lane", name: id, start: iso(from), end: iso(to)}

  defp segment(kind, from, to), do: %{kind: kind, start: iso(from), end: iso(to)}

  defp gap(from, to), do: %{start: iso(from), end: iso(to), reason: "nothing running"}

  defp lanes([]), do: []
  defp lanes(_tasks), do: [%{id: "lane", name: "Lane"}]

  defp layout(ctx, tasks, opts \\ []) do
    gaps = for {from, to} <- Keyword.get(opts, :gaps, []), do: gap(from, to)
    call(ctx, "layout", [lanes(tasks), tasks, nil, gaps])
  end

  defp time_at(ctx, tasks, gaps, position, edge) do
    {:ok, time} = QuickBEAM.call(ctx.js, "timeAt", [lanes(tasks), tasks, gaps, position, edge])
    time
  end

  defp call(ctx, name, args) do
    args = args |> JSON.encode!() |> JSON.decode!()
    {:ok, json} = QuickBEAM.call(ctx.js, name, args)
    JSON.decode!(json)
  end
end
