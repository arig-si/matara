defmodule Mix.Tasks.Matara.Arch.CheckTest do
  use ExUnit.Case, async: true

  alias Mix.Tasks.Matara.Arch.Check

  defp config do
    Reach.Config.normalize(
      layers: [low: ["Low", "Low.*"], high: ["High"]],
      deps: [mode: :allowlist, allowed: [high: [:low]]]
    )
  end

  test "accepts allowed references" do
    references = [
      {High, Low, "lib/high.ex", 2},
      {Low, Low.Other, "lib/low.ex", 4},
      {Low, String, "lib/low.ex", 5}
    ]

    modules = [{High, "lib/high.ex"}, {Low, "lib/low.ex"}, {Low.Other, "lib/low.ex"}]

    assert %{forbidden: forbidden, unlayered: []} = Check.check(references, modules, config())
    assert forbidden == %{}
  end

  test "reports forbidden references, distinct sites and modules in no layer" do
    references = [
      {Low, High, "lib/low.ex", 7},
      {Low, High, "lib/low.ex", 3},
      {Low, High, "lib/low.ex", 3}
    ]

    modules = [{Low, "lib/low.ex"}, {Stray, "lib/stray.ex"}, {Generated, nil}]

    result = Check.check(references, modules, config())

    assert result.forbidden == %{
             {:low, :high, "Low", "High"} => [{"lib/low.ex", 3}, {"lib/low.ex", 7}]
           }

    assert result.unlayered == [{"Generated", nil}, {"Stray", "lib/stray.ex"}]
  end
end
