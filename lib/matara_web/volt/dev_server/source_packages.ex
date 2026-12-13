defmodule MataraWeb.Volt.DevServer.SourcePackages do
  @moduledoc """
  Serves packages to the browser module by module, compiled like the app's own
  sources. Volt's dev server pre-bundles packages without running compile plugins,
  so it cannot serve the ones that ship `.svelte` files.

  A module's URL carries the version of the lockfiles, so browsers can keep it.
  """

  @behaviour Volt.Plugin

  alias MataraWeb.Volt.Build.PackageEntry
  alias NPM.Resolution.PackageResolver

  @prefix "volt-package-"
  @directories ["assets/node_modules", "deps"]
  @lockfiles ["assets/npm.lock", "mix.lock"]
  @unbundled "volt-unbundled"

  @impl true
  def name, do: "source-packages"

  @impl true
  def enforce, do: :pre

  def cacheable?(module_url), do: String.contains?(module_url, "/" <> @prefix)

  @impl true
  def resolve(specifier, @prefix <> importer) do
    [_version, path] = String.split(importer, ":", parts: 2)
    resolve_from(specifier, Path.dirname(path))
  end

  def resolve(specifier, _importer) do
    if PackageEntry.bare?(specifier), do: resolve_bare(specifier)
  end

  @impl true
  def load(@prefix <> module) do
    [_version, path] = String.split(module, ":", parts: 2)
    if package_file?(path), do: {:ok, File.read!(path)}
  end

  def load(_path), do: nil

  @impl true
  def prebundle_alias(_specifier), do: @unbundled

  @impl true
  def prebundle_entry(@unbundled), do: {:source, "unbundled.js", "export {}"}
  def prebundle_entry(_specifier), do: nil

  defp resolve_from("#" <> _ = specifier, directory) do
    specifier
    |> PackageResolver.resolve(Path.expand(directory), conditions: conditions())
    |> source_module()
  end

  defp resolve_from(specifier, directory) do
    cond do
      PackageResolver.relative?(specifier) ->
        specifier
        |> Path.expand(Path.expand(directory))
        |> PackageResolver.try_resolve(extensions: Volt.JS.Extensions.node_resolvable())
        |> source_module()

      PackageEntry.bare?(specifier) ->
        resolve_bare(specifier)

      true ->
        nil
    end
  end

  defp resolve_bare(specifier) do
    specifier
    |> PackageEntry.resolve(Enum.map(@directories, &Path.expand/1), conditions())
    |> source_module()
  end

  defp source_module({:ok, path}),
    do: {:ok, @prefix <> version() <> ":" <> Path.relative_to_cwd(path)}

  defp source_module(_not_found), do: nil

  defp version do
    @lockfiles
    |> Enum.map(fn path ->
      %{mtime: mtime, size: size} = File.stat!(path, time: :posix)
      {mtime, size}
    end)
    |> :erlang.phash2()
    |> Integer.to_string()
  end

  defp conditions, do: ["svelte" | Volt.JS.Resolution.browser_conditions()]

  defp package_file?(path) do
    expanded = Path.expand(path)

    File.regular?(expanded) and
      Enum.any?(@directories, &String.starts_with?(expanded, Path.expand(&1) <> "/"))
  end
end
