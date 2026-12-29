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
    test "keeps a bar open and works it up to now while its Work Item is open", ctx do
      assert %{"workers" => [worker], "gaps" => [], "now" => now} =
               chart(ctx, [item("root", turns: [{1, 2}, {3, nil}])], 5)

      assert %{"name" => "builder", "bars" => [bar]} = worker
      assert %{"start" => "2026-12-02T10:00:00.000", "link" => link} = bar
      assert %{"href" => "/orders/o1?item=root"} = link
      refute bar["end"]
      assert now == "2026-12-02T10:05:00.000"

      assert worked(bar) == [
               {"2026-12-02T10:01:00.000", "2026-12-02T10:02:00.000"},
               {"2026-12-02T10:03:00.000", now}
             ]
    end

    test "ends a bar with its Work Item, and cuts its Turns there", ctx do
      ended = item("a", endedAt: at_ms(4), turns: [{1, nil}, {2, 6}, {5, 6}])
      assert %{"workers" => [%{"bars" => [bar]}]} = chart(ctx, [ended], 9)
      assert %{"end" => "2026-12-02T10:04:00.000"} = bar

      assert worked(bar) == [
               {"2026-12-02T10:01:00.000", "2026-12-02T10:04:00.000"},
               {"2026-12-02T10:02:00.000", "2026-12-02T10:04:00.000"}
             ]
    end

    test "has no now once the Work Order ended", ctx do
      refute chart(ctx, [item("a", endedAt: at_ms(8))], nil)["now"]
    end

    test "puts a Work Item in a row of its Station under the one that created it", ctx do
      items = [
        item("root", []),
        item("a", parentId: "root", station: "writer"),
        item("b", parentId: "root", station: "critic"),
        item("c", parentId: "a", station: "researcher")
      ]

      assert [%{"name" => "builder", "workers" => [writer, critic]}] =
               chart(ctx, items, 5)["workers"]

      assert %{"name" => "writer", "workers" => [%{"name" => "researcher", "workers" => []}]} =
               writer

      assert %{"name" => "critic", "workers" => []} = critic
    end

    test "gives Work Items of one Station in one place one row, with what is under each", ctx do
      items = [
        item("root", []),
        item("a", parentId: "root", station: "writer"),
        item("b", parentId: "root", station: "writer"),
        item("c", parentId: "a", station: "critic"),
        item("d", parentId: "b", station: "critic", parts: [planned("d1")])
      ]

      assert [%{"workers" => [writer]}] = chart(ctx, items, 5)["workers"]
      assert bar_ids(writer) == ["a", "b"]
      assert [critic] = writer["workers"]
      assert bar_ids(critic) == ["c", "d"]
      assert [%{"id" => "d1"}] = critic["parts"]
    end

    test "puts a Work Item under the Work Part it contributes to", ctx do
      items = [
        item("root", parts: [planned("core"), planned("docs", dependsOn: ["core"])]),
        item("a", parentId: "root", partId: "core", station: "writer"),
        item("b", parentId: "root", partId: "docs", station: "writer"),
        item("c", parentId: "root", partId: "core", station: "writer"),
        item("d", parentId: "root", station: "writer"),
        item("e", parentId: "a", station: "critic")
      ]

      assert [root] = chart(ctx, items, 5)["workers"]
      assert [core, docs] = root["parts"]
      assert %{"id" => "core", "after" => [], "workers" => [writer]} = core
      assert bar_ids(writer) == ["a", "c"]
      assert [%{"name" => "critic"}] = writer["workers"]
      assert %{"id" => "docs", "after" => ["core"], "workers" => [other]} = docs
      assert bar_ids(other) == ["b"]
      assert [loose] = root["workers"]
      assert bar_ids(loose) == ["d"]
    end

    test "draws each Work Part in its state, from its start to its end", ctx do
      parts = [
        planned("p"),
        planned("s", state: "started", startedAt: at_ms(1)),
        planned("d", state: "done", startedAt: at_ms(1), endedAt: at_ms(2)),
        planned("c", state: "cancelled", startedAt: at_ms(3), endedAt: at_ms(3))
      ]

      assert [%{"parts" => [planned, started, done, cancelled]}] =
               chart(ctx, [item("root", parts: parts)], 5)["workers"]

      assert %{"state" => "planned"} = planned
      refute planned["start"]
      assert %{"state" => "started", "start" => "2026-12-02T10:01:00.000"} = started
      refute started["end"]
      assert %{"state" => "done", "end" => "2026-12-02T10:02:00.000"} = done

      assert %{
               "state" => "cancelled",
               "start" => "2026-12-02T10:03:00.000",
               "end" => "2026-12-02T10:03:00.000"
             } = cancelled
    end

    test "gives a Work Part the detail it is sent, if any", ctx do
      parts = [planned("a", detail: "$0.25"), planned("b", detail: nil)]

      assert [%{"parts" => [%{"detail" => "$0.25"}, without]}] =
               chart(ctx, [item("root", parts: parts)], 5)["workers"]

      refute Map.has_key?(without, "detail")
    end

    test "folds a stretch of 10 minutes without a Turn and no shorter one", ctx do
      items = [item("a", turns: [{0, 5}]), item("b", turns: [{2, 3}, {15, 20}])]

      assert [%{"start" => "2026-12-02T10:05:00.000", "end" => "2026-12-02T10:15:00.000"}] =
               chart(ctx, items, 29)["gaps"]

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
      assert %{"rows" => [], "pictureWidth" => 100, "height" => 0} = layout(ctx, [])
    end

    test "gives a bar with no length the smallest width", ctx do
      assert [%{"x" => 3, "width" => 6}] = bars(layout(ctx, [worker("a", [bar("a", 0, 0)])]))
    end

    test "places time at 20px a minute", ctx do
      layout = layout(ctx, [worker("a", [bar("a", 0, 5), bar("b", 12, 20)])])

      assert %{"pictureWidth" => 400} = layout
      assert [%{"x" => 3, "width" => 94}, %{"x" => 243, "width" => 154}] = bars(layout)
    end

    test "runs an open bar up to now", ctx do
      layout = layout(ctx, [worker("a", [bar("a", 0, nil)])], now: 10)
      assert [%{"x" => 3, "width" => 194}] = bars(layout)
    end

    test "puts bars of one Worker that overlap below each other", ctx do
      workers = [worker("a", [bar("a", 0, 5), bar("b", 3, 8), bar("c", 6, 9)])]

      assert %{"rows" => [%{"height" => 64}]} = layout = layout(ctx, workers)
      assert [{"a", 6}, {"b", 38}, {"c", 6}] = Enum.map(bars(layout), &{&1["bar"]["id"], &1["y"]})
    end

    test "draws folded time at a fixed width", ctx do
      workers = [worker("a", [bar("a", 0, 5), bar("b", 20, 25)])]

      assert %{"gaps" => [gap], "pictureWidth" => 272} =
               layout = layout(ctx, workers, gaps: [{5, 20}])

      assert %{"x" => 100, "width" => 72, "duration" => "15 min"} = gap
      assert [_, %{"x" => 175, "width" => 94}] = bars(layout)
    end

    test "draws a bar across a fold, with its working time placed by time", ctx do
      workers = [worker("a", [bar("a", 0, 25, [{0, 5}, {20, 25}])])]

      assert [%{"x" => 3, "width" => 266, "working" => working}] =
               bars(layout(ctx, workers, gaps: [{5, 20}]))

      assert [%{"x" => 0, "width" => 97}, %{"x" => 169, "width" => 97}] = working
    end

    test "has no ticks inside folded time", ctx do
      workers = [worker("a", [bar("a", 0, 5), bar("b", 20, 25)])]

      assert %{"ticks" => ticks, "tickLines" => [0, 172]} =
               layout(ctx, workers, gaps: [{5, 20}])

      assert [%{"x" => 0, "label" => "10:00"}, %{"x" => 172, "label" => "10:20"}] = ticks
    end

    test "names the new day on its first tick and in the header", ctx do
      midnight = 14 * 60

      assert %{"ticks" => ticks, "days" => days} =
               layout(ctx, [worker("a", [bar("a", midnight - 5, midnight + 5)])])

      assert ["23:55", "Dec 3 00:00"] = Enum.map(ticks, & &1["label"])
      assert ["Wed, Dec 2", "Thu, Dec 3"] = Enum.map(days, & &1["label"])
    end

    test "joins working time less than a pixel apart", ctx do
      working = [{0, 5}, {5 + 1 / 30, 10}, {11, 15}]

      assert [%{"working" => joined}] =
               bars(layout(ctx, [worker("a", [bar("a", 0, 15, working)])]))

      assert [{0, 197}, {217, 77}] = Enum.map(joined, &{round(&1["x"]), round(&1["width"])})
    end

    test "draws a Worker under another one level deeper", ctx do
      deep = worker("b", [], workers: [worker("c", [bar("c", 0, 5)])])

      assert %{"rows" => rows, "height" => 128} =
               layout(ctx, [worker("a", [], workers: [deep]), worker("d", [])])

      assert [{"a", 0, 0}, {"b", 1, 32}, {"c", 2, 64}, {"d", 0, 96}] =
               Enum.map(rows, &{&1["id"], &1["level"], &1["y"]})
    end
  end

  describe "the parts in the Gantt layout" do
    test "are open while started or while work under them is open, and folded once done", ctx do
      parts = [
        part("done", done: {0, 5}, workers: [worker("w1", [bar("1", 0, 5)])]),
        part("left", done: {0, 5}, workers: [worker("w2", [bar("2", 0, nil)])]),
        part("started", started: 0, workers: [worker("w3", [bar("3", 0, 5)])])
      ]

      workers = [worker("root", [bar("root", 0, nil)], parts: parts)]

      assert ["root", "done", "left", "w2", "started", "w3"] =
               row_ids(layout(ctx, workers, now: 10))

      assert ["root", "done", "w1", "left", "started", "w3"] =
               row_ids(layout(ctx, workers, now: 10, toggled: %{done: true, left: false}))
    end

    test "stay in sight under the first Worker once everything ended", ctx do
      nested = worker("lead", [bar("lead", 0, 5)], parts: [part("inner", done: {0, 5})])
      parts = [part("outer", done: {0, 5}, workers: [nested])]
      workers = [worker("root", [bar("root", 0, 5)], parts: parts)]

      assert ["root", "outer"] = row_ids(layout(ctx, workers))
      assert ["root", "outer", "lead"] = row_ids(layout(ctx, workers, toggled: %{outer: true}))
    end

    test "have a line from their start to their end, or to now", ctx do
      parts = [part("done", done: {0, 5}), part("started", started: 5)]

      assert %{"rows" => [_, done, started]} =
               layout(ctx, [worker("root", [], parts: parts)], now: 10)

      assert %{"x" => 3, "line" => %{"width" => 94}} = done
      assert %{"x" => 103, "line" => %{"width" => 94}} = started
    end

    test "that are cancelled are folded once their work ended, and say so", ctx do
      parts = [part("c", cancelled: {0, 5}, workers: [worker("w", [bar("w", 0, 5)])])]

      assert %{"rows" => [_, cancelled]} =
               layout(ctx, [worker("root", [], parts: parts)], now: 10)

      assert %{
               "open" => false,
               "folds" => true,
               "note" => "cancelled",
               "x" => 3,
               "line" => %{"width" => 94}
             } = cancelled
    end

    test "say their detail only while open, after what they already say", ctx do
      parts = [
        part("done",
          done: {0, 5},
          detail: "5 min · $1.00",
          workers: [worker("w1", [bar("1", 0, 5)])]
        ),
        part("cancelled",
          cancelled: {0, 5},
          detail: "5 min · $2.00",
          workers: [worker("w2", [bar("2", 0, 5)])]
        )
      ]

      workers = [worker("root", [], parts: parts)]
      notes = fn layout -> for %{"kind" => "part", "note" => note} <- layout["rows"], do: note end

      assert notes.(layout(ctx, workers)) == ["", "cancelled"]

      assert notes.(layout(ctx, workers, toggled: %{done: true, cancelled: true})) ==
               ["5 min · $1.00", "cancelled · 5 min · $2.00"]
    end

    test "wait at now while planned, and say for what", ctx do
      parts = [
        part("a", started: 0),
        part("b", []),
        part("c", after: ["a"]),
        part("d", after: ["a", "b"])
      ]

      assert %{"rows" => [_, _ | planned], "arrows" => []} =
               layout(ctx, [worker("root", [], parts: parts)], now: 10)

      assert [{201, nil, "planned"}, {201, nil, "after a"}, {201, nil, "after 2 parts"}] =
               Enum.map(planned, &{&1["x"], &1["line"], &1["note"]})
    end

    test "have an arrow to each part that came after them", ctx do
      parts = [
        part("a", done: {0, 5}),
        part("b", done: {5, 8}, after: ["a"]),
        part("c", done: {8, 9}, after: ["a", "b"])
      ]

      assert %{"arrows" => arrows} = layout(ctx, [worker("root", [], parts: parts)])
      assert ["a>b", "a>c", "b>c"] = Enum.map(arrows, & &1["id"])
    end

    test "have a rail beside them under a Worker with a plan of its own", ctx do
      inner = [part("inner", started: 0, workers: [worker("w", [bar("w", 0, nil)])])]
      lead = worker("lead", [bar("lead", 0, nil)], parts: inner)
      parts = [part("outer", started: 0, workers: [lead])]

      assert %{"rows" => rows, "rails" => [rail]} =
               layout(ctx, [worker("root", [], parts: parts)], now: 5)

      assert [{"root", 0}, {"outer", 0}, {"lead", 0}, {"inner", 1}, {"w", 1}] =
               Enum.map(rows, &{&1["id"], &1["level"]})

      assert %{"id" => "lead", "level" => 0, "top" => 94, "bottom" => 162} = rail
    end
  end

  defp at_ms(minutes), do: @start + round(minutes * @minute)

  defp iso(minutes),
    do: minutes |> at_ms() |> DateTime.from_unix!(:millisecond) |> DateTime.to_iso8601()

  defp item(id, attrs) do
    {turns, attrs} = Keyword.pop(attrs, :turns, [])

    attrs = Map.new(attrs)
    station = Map.get(attrs, :station, "builder")

    Map.merge(
      %{
        id: id,
        parentId: nil,
        partId: nil,
        title: id,
        stationId: station,
        station: station,
        createdAt: @start,
        endedAt: nil,
        turns: for({from, to} <- turns, do: %{from: at_ms(from), to: to && at_ms(to)}),
        parts: []
      },
      attrs
    )
  end

  defp planned(id, attrs \\ []) do
    Map.merge(
      %{
        id: id,
        key: id,
        title: id,
        state: "planned",
        dependsOn: [],
        startedAt: nil,
        endedAt: nil
      },
      Map.new(attrs)
    )
  end

  defp bar_ids(worker), do: Enum.map(worker["bars"], & &1["id"])

  defp chart(ctx, items, now), do: call(ctx, "chart", [%{now: now && at_ms(now), items: items}])

  defp worked(bar), do: for(s <- bar["working"], do: {s["start"], s["end"]})

  defp worker(id, bars, under \\ []),
    do: Map.merge(%{id: id, name: id, bars: bars}, Map.new(under))

  defp bar(id, from, to, working \\ []) do
    %{id: id, name: id, start: iso(from), end: to && iso(to), working: Enum.map(working, &span/1)}
  end

  defp part(id, attrs) do
    {time, attrs} = Keyword.split(attrs, [:started, :done, :cancelled])

    time =
      case time do
        [] -> %{state: "planned"}
        [started: from] -> %{state: "started", start: iso(from)}
        [done: span] -> Map.put(span(span), :state, "done")
        [cancelled: span] -> Map.put(span(span), :state, "cancelled")
      end

    %{id: id, title: id} |> Map.merge(time) |> Map.merge(Map.new(attrs))
  end

  defp span({from, to}), do: %{start: iso(from), end: iso(to)}

  defp bars(layout), do: Enum.flat_map(layout["rows"], &(&1["bars"] || []))
  defp row_ids(layout), do: Enum.map(layout["rows"], & &1["id"])

  defp layout(ctx, workers, opts \\ []) do
    now = opts[:now] && iso(opts[:now])
    gaps = Enum.map(opts[:gaps] || [], &span/1)
    call(ctx, "layout", [workers, now, gaps, opts[:toggled] || %{}])
  end

  defp call(ctx, name, args) do
    args = args |> JSON.encode!() |> JSON.decode!()
    {:ok, json} = QuickBEAM.call(ctx.js, name, args)
    JSON.decode!(json)
  end
end
