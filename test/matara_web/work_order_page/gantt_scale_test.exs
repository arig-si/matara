defmodule MataraWeb.WorkOrderPage.GanttScaleTest do
  use ExUnit.Case, async: true

  alias MataraWeb.WorkOrderPage.GanttScale

  @start ~U[2026-12-02 10:00:00Z]

  defp at(minutes), do: DateTime.add(@start, minutes * 60, :second)

  defp item(attrs) do
    Map.merge(
      %{
        started_at: @start,
        ended_at: nil,
        states: [],
        working: [],
        needs_you: [],
        holds: [],
        paused_at: nil,
        held_at: nil
      },
      attrs
    )
  end

  defp data(items, now),
    do: %{started_at: @start, work_items: items, now: now}

  test "a running Work Order has a now line at the end of the scale" do
    scale = GanttScale.build(data([item(%{working: [%{from: at(0), to: nil}]})], at(30)))

    assert scale.now_x == scale.width
    assert scale.now_x > 0
  end

  test "an ended Work Order has no now line" do
    ended = item(%{ended_at: at(30), working: [%{from: at(0), to: at(30)}]})
    scale = GanttScale.build(data([ended], nil))

    assert scale.now_x == nil
    assert scale.t1 == GanttScale.ms(at(30))
  end

  test "a long quiet stretch is folded into a band" do
    items = [
      item(%{
        ended_at: at(300),
        working: [%{from: at(0), to: at(20)}, %{from: at(280), to: at(300)}]
      })
    ]

    scale = GanttScale.build(data(items, nil))

    assert [:span, :band, :span] = Enum.map(scale.segments, & &1.kind)
    assert [%{reason: "nothing running"}] = Enum.filter(scale.segments, &(&1.kind == :band))
  end

  test "a band is explained by the Work Item state it covers" do
    states = [
      %{state: "in_handoff", from: at(0), to: at(5)},
      %{state: "in_work", from: at(5), to: at(20)},
      %{state: "in_review", from: at(20), to: at(300)},
      %{state: "accepted", from: at(300), to: nil}
    ]

    items = [
      item(%{
        ended_at: at(300),
        states: states,
        working: [%{from: at(5), to: at(20)}, %{from: at(299), to: at(300)}]
      })
    ]

    assert [%{reason: "delivered, waiting for you"}] =
             data(items, nil)
             |> GanttScale.build()
             |> Map.fetch!(:segments)
             |> Enum.filter(&(&1.kind == :band))
  end

  test "bars are placed inside the scale and a paused Work Item ends at the pause" do
    paused =
      item(%{
        working: [%{from: at(0), to: at(10)}],
        paused_at: at(10),
        needs_you: [{at(10), nil}]
      })

    scale = GanttScale.build(data([paused], at(20)))
    bars = GanttScale.bars(scale, paused)

    assert bars.shown?
    assert [%{left: left, width: work}] = bars.work
    assert_in_delta left, 0.0, 0.001
    assert_in_delta bars.span.width, work, 0.001
    assert [%{width: needs}] = bars.needs
    assert needs > 0
  end

  test "a Work Item that never worked is not shown unless it ended" do
    scale = GanttScale.build(data([item(%{})], at(5)))

    refute GanttScale.bars(scale, item(%{})).shown?
    assert GanttScale.bars(scale, item(%{ended_at: at(1)})).shown?
  end
end
