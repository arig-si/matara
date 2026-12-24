if Code.ensure_loaded?(Reach.Config) do
  defmodule Mix.Tasks.Matara.Arch.Check do
    @shortdoc "Checks every module reference and call against .reach.exs"

    @moduledoc """
    Fails when a module under `lib/` references a module in a layer it may not
    depend on, calls a function it may not call, or is in no layer.

        mix matara.arch.check

    The layers, the dependencies each one may have and the forbidden calls come
    from `.reach.exs`. `mix reach.check --arch` applies them to remote function
    calls only. This task recompiles the project with a compiler tracer, so it also
    counts function captures such as `&Mod.fun/1`, macro calls, struct use and plain
    module names, such as Ecto query sources, schema associations, `defdelegate`
    targets and modules passed as arguments. Typespecs are not counted, and neither
    are calls whose module is only known at runtime.

    The task fails on a forbidden reference, on a forbidden call and on a module of
    the compiled application that is in no layer, whether or not it references
    anything. A protocol implementation is part of the module it is for.

    It runs in the `dev` environment, where the application is the code under
    `lib/` and includes the development routes.
    """

    use Mix.Task

    alias Reach.Check.Architecture
    alias Reach.Config

    @tracer "lib/mix/tasks/matara.arch.check/reference_tracer.exs"

    @impl Mix.Task
    def run([]) do
      {references, calls} = trace()
      result = check(references, calls, app_modules(), read_config())

      case failures(result) do
        [] ->
          Mix.shell().info("Architecture check passed.")

        failures ->
          Mix.raise(Enum.join(["Architecture check failed." | failures], "\n\n"))
      end
    end

    def run(_args), do: Mix.raise("Usage: mix matara.arch.check")

    def check(references, calls, modules, %Config{
          calls: %{forbidden: call_rules},
          deps: %{mode: :allowlist, allowed: allowed},
          layers: layers
        }) do
      layer_of =
        references
        |> Enum.flat_map(fn {caller, callee, _file, _line} -> [caller, callee] end)
        |> Enum.uniq()
        |> Map.new(&{&1, layer(&1, layers)})

      forbidden =
        references
        |> Enum.flat_map(fn {caller, callee, file, line} ->
          from = layer_of[caller]
          to = layer_of[callee]

          if from && to && from != to && to not in Keyword.get(allowed, from, []),
            do: [{{from, to, inspect(caller), inspect(callee)}, {file, line}}],
            else: []
        end)
        |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
        |> Map.new(fn {pair, sites} -> {pair, sites |> Enum.uniq() |> Enum.sort()} end)

      unlayered =
        for {module, file} <- modules, !layer(module, layers), uniq: true do
          {inspect(module), file}
        end

      %{
        forbidden: forbidden,
        forbidden_calls: forbidden_calls(calls, call_rules),
        unlayered: Enum.sort(unlayered)
      }
    end

    defp forbidden_calls(calls, rules) do
      calls
      |> Enum.filter(fn {caller, call, _file, _line} ->
        Enum.any?(rules, &forbids?(&1, caller, call))
      end)
      |> Enum.map(fn {caller, {module, function, arity}, file, line} ->
        {inspect(caller), "#{inspect(module)}.#{function}/#{arity}", file, line}
      end)
      |> Enum.uniq()
      |> Enum.sort()
    end

    defp forbids?({callers, patterns}, caller, call),
      do: forbids?({callers, patterns, []}, caller, call)

    defp forbids?({callers, patterns, opts}, caller, {module, function, arity}) do
      name = "#{inspect(module)}.#{function}"

      Architecture.module_matches_any?(caller, List.wrap(callers)) and
        not Architecture.module_matches_any?(caller, List.wrap(opts[:except])) and
        Enum.any?(List.wrap(patterns), fn pattern ->
          Architecture.glob_match?(name, pattern) or
            Architecture.glob_match?("#{name}/#{arity}", pattern)
        end)
    end

    defp read_config do
      case Config.from_terms(Config.read!()) do
        {:ok, config} -> config
        {:error, errors} -> Mix.raise("Invalid .reach.exs: #{inspect(errors)}")
      end
    end

    defp trace do
      Mix.Task.run("compile")
      [{tracer, _binary}] = Code.compile_file(@tracer)
      tracer.start()

      Code.put_compiler_option(:ignore_already_consolidated, true)
      Mix.Task.reenable("compile.elixir")

      case Mix.Task.run("compile.elixir", ["--force", "--tracer", inspect(tracer)]) do
        {:error, _diagnostics} -> Mix.raise("Architecture check failed: compilation failed.")
        _ok -> {tracer.references(), tracer.calls()}
      end
    end

    defp app_modules do
      Application.load(:matara)

      for module <- Application.spec(:matara, :modules), Code.ensure_loaded!(module) do
        owner =
          if function_exported?(module, :__impl__, 1), do: module.__impl__(:for), else: module

        {owner, source_file(module)}
      end
    end

    defp source_file(module) do
      if source = module.module_info(:compile)[:source],
        do: source |> to_string() |> Path.relative_to_cwd()
    end

    defp layer(module, layers) do
      Enum.find_value(layers, fn {layer, patterns} ->
        if Architecture.module_matches_any?(module, List.wrap(patterns)), do: layer
      end)
    end

    defp failures(%{forbidden: forbidden, forbidden_calls: calls, unlayered: unlayered}) do
      Enum.reject(
        [
          section(
            Enum.sort(forbidden),
            "Forbidden references:",
            fn {{from, to, caller, callee}, sites} ->
              sites = Enum.map_join(sites, "", fn {file, line} -> "\n      #{file}:#{line}" end)
              "#{from} -> #{to}: #{caller} -> #{callee}#{sites}"
            end
          ),
          section(calls, "Forbidden calls:", fn {caller, call, file, line} ->
            "#{caller} -> #{call}\n      #{file}:#{line}"
          end),
          section(unlayered, "Modules in no layer of .reach.exs:", fn
            {module, nil} -> module
            {module, file} -> "#{module} (#{file})"
          end)
        ],
        &is_nil/1
      )
    end

    defp section([], _title, _format), do: nil

    defp section(items, title, format),
      do: Enum.map_join([title | Enum.map(items, format)], "\n  ", & &1)
  end
end
