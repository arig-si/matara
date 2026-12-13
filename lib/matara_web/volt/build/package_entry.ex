defmodule MataraWeb.Volt.Build.PackageEntry do
  @moduledoc """
  Finds the file a package import stands for, under the given export conditions.
  """

  alias NPM.Resolution.PackageResolver

  def bare?(specifier) do
    not PackageResolver.relative?(specifier) and Path.type(specifier) == :relative and
      not String.starts_with?(specifier, ["@ducktory/", "#", "volt:", "@oxc-project/", "node:"])
  end

  def resolve(specifier, directories, conditions) do
    Enum.find_value(directories, &resolve_in(specifier, &1, conditions))
  end

  defp resolve_in(specifier, directory, conditions) do
    {package, subpath} = PackageResolver.split_specifier(specifier)
    package_directory = Path.join(directory, package)

    with true <- File.dir?(package_directory),
         {:ok, path} <-
           PackageResolver.resolve_entry(package_directory,
             subpath: subpath || ".",
             conditions: conditions,
             extensions: Volt.JS.Extensions.node_resolvable()
           ) do
      {:ok, path}
    else
      _ -> nil
    end
  end
end
