defmodule MataraWeb.Volt.ServerBundleWatcher do
  @moduledoc """
  Rebuilds the server rendering bundle in development when its sources change. The
  server renders with the previous bundle until the new one is built.
  """

  alias MataraWeb.Volt.Build

  require Logger

  @directories ["assets/ducktory", "../ducktory-design-system/src"]
  @sources "assets/ducktory/**/*.{js,svelte,ts}"

  def run do
    case FileSystem.start_link(dirs: Enum.map(@directories, &Path.expand/1)) do
      {:ok, watcher} -> FileSystem.subscribe(watcher)
      other -> Logger.warning("The server bundle will not rebuild on change: #{inspect(other)}")
    end

    watch(rebuild())
  end

  defp watch(built) do
    receive do
      {:file_event, _watcher, _event} ->
        if sources() == built do
          watch(built)
        else
          settle()
          watch(rebuild())
        end
    end
  end

  defp settle do
    receive do
      {:file_event, _watcher, _event} -> settle()
    after
      100 -> :ok
    end
  end

  defp sources do
    for path <- Path.wildcard(@sources), do: {path, File.read(path)}
  end

  defp rebuild do
    built = sources()

    case Build.build_server_bundle() do
      {:ok, _bundle} -> Logger.info("Built the server rendering bundle")
      {:error, reason} -> Logger.error("Server bundle build failed: #{inspect(reason)}")
    end

    built
  rescue
    error ->
      Logger.error(Exception.format(:error, error, __STACKTRACE__))
      nil
  end
end
