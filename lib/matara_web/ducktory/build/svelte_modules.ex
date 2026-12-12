defmodule MataraWeb.Ducktory.Build.SvelteModules do
  @moduledoc """
  Compiles `.svelte.js` and `.svelte.ts` modules, which use runes outside a component.
  Volt's Svelte plugin only compiles `.svelte` files.
  """

  @behaviour Volt.Plugin

  alias Volt.JS.Runtime
  alias Volt.JS.Runtime.PackageSet

  @entry """
  import { compileModule } from 'svelte/compiler'

  globalThis.compileSvelteModule = (source, options) => compileModule(source, options).js.code
  """

  @impl true
  def name, do: "svelte-modules"

  @impl true
  def compile(path, source, opts), do: compile(path, source, opts, [])

  def compile(path, source, _opts, plugin_opts) do
    {file, _query} = Volt.URL.split_query(path)

    cond do
      String.ends_with?(file, ".svelte.js") -> compile_module(file, source, plugin_opts)
      String.ends_with?(file, ".svelte.ts") -> compile_typescript(file, source, plugin_opts)
      true -> nil
    end
  end

  defp compile_typescript(file, source, plugin_opts) do
    case OXC.transform(source, Path.basename(file)) do
      {:ok, %{code: code}} -> compile_module(file, code, plugin_opts)
      {:ok, code} -> compile_module(file, code, plugin_opts)
      {:error, _} = error -> error
    end
  end

  defp compile_module(file, source, plugin_opts) do
    options = %{
      filename: file,
      generate: Keyword.get(plugin_opts, :generate, :client),
      dev: false
    }

    with {:ok, code} <- Runtime.call(runtime(), "compileSvelteModule", [source, options]) do
      {:ok, %Volt.Pipeline.Result{code: code}}
    end
  end

  defp runtime do
    Volt.Plugin.Svelte.runtime_package_set()
    |> PackageSet.runtime_opts(
      name: __MODULE__.Runtime,
      apis: [:browser, :node],
      entry: {:source, @entry, "compile-svelte-module.ts"},
      bundle: true,
      max_stack_size: 16 * 1024 * 1024
    )
    |> Runtime.ensure!()
  end
end
