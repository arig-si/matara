defmodule MataraWeb.Ducktory.Build.ServerResolve do
  @moduledoc """
  Resolves packages for the server rendering bundle. Volt resolves every bare import
  with browser conditions, which would bundle Svelte's client runtime.
  """

  @behaviour Volt.Plugin

  alias NPM.Resolution.PackageResolver
  alias Volt.JS.Runtime.PackageSet
  alias Volt.Plugin.Svelte

  @conditions ["svelte", "import", "default"]

  @impl true
  def name, do: "server-resolve"

  @impl true
  def enforce, do: :pre

  @impl true
  def resolve(specifier, importer) do
    if bare?(specifier) do
      specifier |> search_dirs(importer) |> Enum.find_value(&resolve_in(specifier, &1))
    end
  end

  defp bare?(specifier) do
    not PackageResolver.relative?(specifier) and Path.type(specifier) == :relative and
      not String.starts_with?(specifier, ["@ducktory/", "#", "volt:", "@oxc-project/", "node:"])
  end

  defp search_dirs("svelte" <> rest, _importer)
       when rest == "" or binary_part(rest, 0, 1) == "/" do
    [PackageSet.install!(Svelte.runtime_package_set()).node_modules]
  end

  defp search_dirs(_specifier, importer) do
    importer_dirs =
      if importer, do: [PackageResolver.find_node_modules(Path.dirname(importer))], else: []

    Enum.reject(importer_dirs, &is_nil/1) ++
      [
        Path.expand("assets/node_modules"),
        Path.expand("deps"),
        PackageSet.install!(Svelte.runtime_package_set()).node_modules
      ]
  end

  defp resolve_in(specifier, node_modules) do
    {package, subpath} = PackageResolver.split_specifier(specifier)
    directory = Path.join(node_modules, package)

    with true <- File.dir?(directory),
         {:ok, path} <-
           PackageResolver.resolve_entry(directory,
             subpath: subpath || ".",
             conditions: @conditions,
             extensions: Volt.JS.Extensions.node_resolvable()
           ) do
      {:ok, path}
    else
      _ -> nil
    end
  end
end
