defmodule Mix.Tasks.Matara.Arch.CheckTest do
  use ExUnit.Case, async: true

  alias Mix.Tasks.Matara.Arch.Check

  defp config do
    Reach.Config.normalize(
      layers: [low: ["Low", "Low.*"], high: ["High"]],
      deps: [mode: :allowlist, allowed: [high: [:low]]],
      calls: [
        forbidden: [
          {"High", ["Low.*.*", "Low.one/1"]},
          {"*", "Low.reserved", except: ["Low.*"]}
        ]
      ]
    )
  end

  test "accepts allowed references" do
    references = [
      {High, Low, "lib/high.ex", 2},
      {Low, Low.Other, "lib/low.ex", 4},
      {Low, String, "lib/low.ex", 5}
    ]

    modules = [{High, "lib/high.ex"}, {Low, "lib/low.ex"}, {Low.Other, "lib/low.ex"}]

    assert %{forbidden: forbidden, unlayered: []} = Check.check(references, [], modules, config())
    assert forbidden == %{}
  end

  test "reports forbidden references, distinct sites and modules in no layer" do
    references = [
      {Low, High, "lib/low.ex", 7},
      {Low, High, "lib/low.ex", 3},
      {Low, High, "lib/low.ex", 3}
    ]

    modules = [{Low, "lib/low.ex"}, {Stray, "lib/stray.ex"}, {Generated, nil}]

    result = Check.check(references, [], modules, config())

    assert result.forbidden == %{
             {:low, :high, "Low", "High"} => [{"lib/low.ex", 3}, {"lib/low.ex", 7}]
           }

    assert result.unlayered == [{"Generated", nil}, {"Stray", "lib/stray.ex"}]
  end

  test "reports forbidden calls" do
    calls = [
      {High, {Low.Inner, :get, 1}, "lib/high.ex", 2},
      {High, {Low, :one, 1}, "lib/high.ex", 3},
      {High, {Low, :one, 2}, "lib/high.ex", 4},
      {High, {Low, :get, 1}, "lib/high.ex", 5},
      {High, {Low, :reserved, 0}, "lib/high.ex", 6},
      {Low.Inner, {Low, :reserved, 0}, "lib/low.ex", 7}
    ]

    assert Check.check([], calls, [], config()).forbidden_calls == [
             {"High", "Low.Inner.get/1", "lib/high.ex", 2},
             {"High", "Low.one/1", "lib/high.ex", 3},
             {"High", "Low.reserved/0", "lib/high.ex", 6}
           ]
  end

  test "traces direct calls, captures, delegates and imported functions" do
    [{tracer, _binary}] =
      Code.compile_file("lib/mix/tasks/matara.arch.check/reference_tracer.exs")

    tracer.start()

    source = """
    defmodule Mix.Tasks.Matara.Arch.CheckTest.Traced do
      import Path, only: [basename: 1]
      def direct(path), do: Path.dirname(path)
      def expanded, do: &Path.join(&1, "file")
      def captured, do: &Path.extname/1
      defdelegate type(path), to: Path
      def imported(path), do: basename(path)
    end
    """

    env = %{Code.env_for_eval(file: "lib/traced.ex") | tracers: [tracer]}
    source |> Code.string_to_quoted!() |> Code.eval_quoted_with_env([], env)

    calls =
      for {_caller, {Path, name, arity}, _file, line} <- tracer.calls(), do: {line, name, arity}

    assert Enum.sort(calls) == [
             {3, :dirname, 1},
             {4, :join, 2},
             {5, :extname, 1},
             {6, :type, 1},
             {7, :basename, 1}
           ]
  end
end
