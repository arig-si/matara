defmodule MataraWeb.Volt.Build.ServerResolve do
  @moduledoc """
  Resolves packages for the server rendering bundle. Volt resolves every bare import
  with browser conditions, which would bundle Svelte's client runtime.
  """

  @behaviour Volt.Plugin

  alias MataraWeb.Volt.Build.PackageEntry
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
    if PackageEntry.bare?(specifier) do
      PackageEntry.resolve(specifier, search_dirs(specifier, importer), @conditions)
    end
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
end
