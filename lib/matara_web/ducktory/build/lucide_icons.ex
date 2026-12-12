defmodule MataraWeb.Ducktory.Build.LucideIcons do
  @moduledoc """
  Replaces the `@lucide/svelte` barrel with a module exporting the icons the sources
  import. Volt compiles every module a barrel re-exports, here over 2000 components.
  """

  @behaviour Volt.Plugin

  @module "volt:lucide-icons.js"
  @package "assets/node_modules/@lucide/svelte/dist"

  @impl true
  def name, do: "lucide-icons"

  @impl true
  def enforce, do: :pre

  @impl true
  def resolve("@lucide/svelte", _importer), do: {:ok, @module}
  def resolve(_specifier, _importer), do: nil

  @impl true
  def load(@module) do
    files = icon_files()

    code =
      Enum.map_join(imported_names(), "\n", fn name ->
        ~s(export { default as #{name} } from "@lucide/svelte/icons/#{Map.fetch!(files, name)}")
      end)

    {:ok, code}
  end

  def load(_path), do: nil

  defp imported_names do
    "assets/ducktory/**/*.{svelte,ts,js}"
    |> Path.wildcard()
    |> Enum.flat_map(fn path ->
      ~r/import\s*\{([^}]*)\}\s*from\s*['"]@lucide\/svelte['"]/
      |> Regex.scan(File.read!(path), capture: :all_but_first)
      |> Enum.flat_map(fn [names] -> String.split(names, ",", trim: true) end)
    end)
    |> Enum.map(&(&1 |> String.trim() |> String.split(~r/\s+as\s+/) |> hd()))
    |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "type ")))
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp icon_files do
    [Path.join(@package, "icons/index.js") | Path.wildcard(Path.join(@package, "aliases/*.js"))]
    |> Enum.flat_map(fn path ->
      ~r/export\s*\{([^}]*)\}\s*from\s*['"](?:\.\.?\/)(?:icons\/)?([\w-]+)(?:\.js|\.svelte)?['"]/
      |> Regex.scan(without_comments(path), capture: :all_but_first)
      |> Enum.flat_map(fn [exports, file] ->
        ~r/default as (\w+)/
        |> Regex.scan(exports, capture: :all_but_first)
        |> Enum.map(fn [name] -> {name, file} end)
      end)
    end)
    |> Map.new()
  end

  defp without_comments(path), do: String.replace(File.read!(path), ~r{/\*.*?\*/}s, "")
end
