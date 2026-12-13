defmodule MataraWeb.Volt.DevServer.SourcePackages do
  @moduledoc """
  Serves packages to the browser module by module, compiled like the app's own
  sources. Volt's dev server pre-bundles packages without running compile plugins,
  so it cannot serve the ones that ship `.svelte` files.

  A module's URL carries the version of the lockfiles, so browsers can keep it.
  An import nothing resolves gets a module that fails to compile, so the browser
  shows which import it is and where it comes from.
  """

  @behaviour Volt.Plugin

  alias MataraWeb.Volt.Build.PackageEntry
  alias NPM.Resolution.PackageResolver
  alias Volt.JS.Specifier

  require Logger

  @prefix "volt-package-"
  @directories ["assets/node_modules", "deps"]
  @lockfiles ["assets/npm.lock", "mix.lock"]
  @unbundled "volt-unbundled"
  @unresolved "volt-unresolved:"

  @impl true
  def name, do: "source-packages"

  @impl true
  def enforce, do: :pre

  def cacheable?(module_url), do: String.contains?(module_url, "/" <> @prefix)

  def unresolved_import(@unresolved <> encoded) do
    [specifier, importer] = encoded |> Base.url_decode64!(padding: false) |> Jason.decode!()
    %{specifier: specifier, importer: importer}
  end

  def unresolved_import(_module), do: nil

  def clear_unresolved(session) do
    for %{file: @unresolved <> _ = module} <- Volt.HMR.Errors.list(session) do
      Volt.HMR.clear_error(module, session: session)
    end
  end

  @impl true
  def resolve(specifier, @prefix <> importer) do
    [_version, path] = String.split(importer, ":", parts: 2)
    resolve_from(specifier, Path.dirname(path)) || unresolved(specifier, path)
  end

  def resolve(specifier, importer) do
    if package_import?(specifier),
      do: resolve_bare(specifier) || unresolved(specifier, importer)
  end

  @impl true
  def load(@prefix <> module) do
    [_version, path] = String.split(module, ":", parts: 2)
    if package_file?(path), do: {:ok, File.read!(path)}
  end

  def load(@unresolved <> _), do: {:ok, ""}
  def load(_path), do: nil

  @impl true
  def compile(module, _source, _opts) do
    with %{specifier: specifier, importer: importer} <- unresolved_import(module) do
      message = ~s(Cannot resolve "#{specifier}", imported by #{importer})
      Logger.error(message)
      {:error, message}
    end
  end

  @impl true
  def prebundle_alias(specifier) do
    if not Specifier.oxc_runtime_helper?(specifier), do: @unbundled
  end

  @impl true
  def prebundle_entry(@unbundled), do: {:source, "unbundled.js", "export {}"}
  def prebundle_entry(_specifier), do: nil

  defp package_import?(specifier) do
    not PackageResolver.relative?(specifier) and Path.type(specifier) == :relative and
      not String.starts_with?(specifier, ["#", "volt:"]) and
      not Specifier.oxc_runtime_helper?(specifier) and
      Volt.JS.Resolver.resolve(specifier, Application.get_env(:volt, :aliases, %{})) == :pass
  end

  defp unresolved(specifier, importer) do
    module = Jason.encode!([specifier, Path.relative_to_cwd(importer)])
    {:ok, @unresolved <> Base.url_encode64(module, padding: false)}
  end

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
