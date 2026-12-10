if Code.ensure_loaded?(Reach.Config) do
  defmodule Mix.Tasks.Matara.Arch.Check do
    @shortdoc "Checks every module reference against the layers in .reach.exs"

    @moduledoc """
    Fails when a module under `lib/` references a module in a layer it may not
    depend on.

        mix matara.arch.check

    The layers and the forbidden dependencies come from `.reach.exs`.
    `mix reach.check --arch` applies them to remote function calls only. This task
    recompiles the project with a compiler tracer, so it also counts macro calls,
    struct use and plain module names, such as Ecto query sources, schema
    associations, `defdelegate` targets and modules passed as arguments. Typespecs
    are not counted.

    Known violations are the `except_edges` of a forbidden dependency, one exact
    `{caller, callee}` pair of module names each. The task fails on a forbidden
    pair that is not recorded, on a recorded pair that no longer exists, and on a
    module under `lib/` that is in no layer.
    """

    use Mix.Task

    alias Reach.Check.Architecture
    alias Reach.Config

    @tracer "lib/mix/tasks/matara.arch.check/reference_tracer.exs"

    @impl Mix.Task
    def run([]) do
      config = read_config()
      result = check(collect_references(), config)

      case failures(result) do
        [] ->
          Mix.shell().info(summary(result, config))

        failures ->
          Mix.raise(Enum.join(["Architecture check failed." | failures], "\n\n"))
      end
    end

    def run(_args), do: Mix.raise("Usage: mix matara.arch.check")

    def check(references, %Config{deps: %{mode: :forbidlist} = deps, layers: layers}) do
      layer_of =
        references
        |> Enum.flat_map(fn {caller, callee, _file, _line} -> [caller, callee] end)
        |> Enum.uniq()
        |> Map.new(&{&1, layer(&1, layers)})

      recorded =
        Map.new(deps.forbidden, fn
          {from, to} -> {{from, to}, []}
          {from, to, opts} -> {{from, to}, Keyword.get(opts, :except_edges, [])}
        end)

      found =
        references
        |> Enum.flat_map(fn {caller, callee, file, line} ->
          from = layer_of[caller]
          to = layer_of[callee]

          if Map.has_key?(recorded, {from, to}),
            do: [{{from, to, inspect(caller), inspect(callee)}, {file, line}}],
            else: []
        end)
        |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
        |> Map.new(fn {pair, sites} -> {pair, sites |> Enum.uniq() |> Enum.sort()} end)

      known =
        for {{from, to}, edges} <- recorded, {caller, callee} <- edges, uniq: true do
          {from, to, caller, callee}
        end

      unlayered =
        for {caller, _callee, file, _line} <- references, !layer_of[caller], uniq: true do
          {inspect(caller), file}
        end

      %{
        found: found,
        unrecorded: Enum.sort(Map.keys(found) -- known),
        stale: Enum.sort(known -- Map.keys(found)),
        unlayered: Enum.sort(unlayered)
      }
    end

    defp read_config do
      case Config.from_terms(Config.read!()) do
        {:ok, config} -> config
        {:error, errors} -> Mix.raise("Invalid .reach.exs: #{inspect(errors)}")
      end
    end

    defp collect_references do
      Mix.Task.run("compile")
      [{tracer, _binary}] = Code.compile_file(@tracer)
      tracer.start()

      Code.put_compiler_option(:ignore_already_consolidated, true)
      Mix.Task.reenable("compile.elixir")

      case Mix.Task.run("compile.elixir", ["--force", "--tracer", inspect(tracer)]) do
        {:error, _diagnostics} -> Mix.raise("Architecture check failed: compilation failed.")
        _ok -> tracer.references()
      end
    end

    defp layer(module, layers) do
      Enum.find_value(layers, fn {layer, patterns} ->
        if Architecture.module_matches_any?(module, List.wrap(patterns)), do: layer
      end)
    end

    defp failures(%{found: found, unrecorded: unrecorded, stale: stale, unlayered: unlayered}) do
      Enum.reject(
        [
          section(
            unrecorded,
            "Forbidden references that are not recorded in .reach.exs:",
            fn {from, to, caller, callee} = pair ->
              sites =
                Enum.map_join(found[pair], "", fn {file, line} -> "\n      #{file}:#{line}" end)

              "#{from} -> #{to}: #{caller} -> #{callee}#{sites}"
            end
          ),
          section(
            stale,
            "Pairs recorded in .reach.exs that no longer exist. Remove them:",
            fn {from, to, caller, callee} ->
              "#{from} -> #{to}: {#{inspect(caller)}, #{inspect(callee)}}"
            end
          ),
          section(unlayered, "Modules in no layer of .reach.exs:", fn {module, file} ->
            "#{module} (#{file})"
          end)
        ],
        &is_nil/1
      )
    end

    defp section([], _title, _format), do: nil

    defp section(items, title, format),
      do: Enum.map_join([title | Enum.map(items, format)], "\n  ", & &1)

    defp summary(%{found: found}, config) do
      by_layers = Enum.group_by(found, fn {{from, to, _, _}, _} -> {from, to} end)

      rows =
        for rule <- config.deps.forbidden,
            key = {elem(rule, 0), elem(rule, 1)},
            pairs = by_layers[key] do
          {from, to} = key
          "  #{from} -> #{to}: #{counts(pairs)}"
        end

      Enum.join(
        ["Architecture check passed. Known violations:"] ++ rows ++ ["  total: #{counts(found)}"],
        "\n"
      )
    end

    defp counts(pairs) do
      sites = Enum.sum_by(pairs, fn {_pair, sites} -> length(sites) end)
      "#{Enum.count(pairs)} pairs, #{sites} sites"
    end
  end
end
