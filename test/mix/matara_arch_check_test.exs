defmodule Mix.Tasks.Matara.Arch.CheckTest do
  use ExUnit.Case, async: true

  alias Mix.Tasks.Matara.Arch.Check

  defp config(except_edges) do
    Reach.Config.normalize(
      layers: [low: ["Low", "Low.*"], high: ["High"]],
      deps: [forbidden: [{:low, :high, except_edges: except_edges}]]
    )
  end

  test "accepts a recorded pair and allowed references, and counts distinct sites" do
    references = [
      {Low, High, "lib/low.ex", 3},
      {Low, High, "lib/low.ex", 3},
      {Low, High, "lib/low.ex", 7},
      {High, Low, "lib/high.ex", 2},
      {Low, Low.Other, "lib/low.ex", 4},
      {Low, String, "lib/low.ex", 5}
    ]

    result = Check.check(references, config([{"Low", "High"}]))

    assert result.found == %{
             {:low, :high, "Low", "High"} => [{"lib/low.ex", 3}, {"lib/low.ex", 7}]
           }

    assert %{unrecorded: [], stale: [], unlayered: []} = result
  end

  test "reports unrecorded pairs, stale pairs and modules in no layer" do
    references = [{Low.Other, High, "lib/low/other.ex", 1}, {Stray, High, "lib/stray.ex", 1}]

    assert %{
             unrecorded: [{:low, :high, "Low.Other", "High"}],
             stale: [{:low, :high, "Low", "High"}],
             unlayered: [{"Stray", "lib/stray.ex"}]
           } = Check.check(references, config([{"Low", "High"}]))
  end
end
