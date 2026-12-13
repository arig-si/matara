defmodule MataraWeb.Volt.ServerBundleWatcher do
  @moduledoc """
  Rebuilds the server rendering bundle in development when its sources change. The
  old bundle is removed first, so pages loaded during the rebuild render in the
  browser instead of showing the previous version.
  """

  alias MataraWeb.Volt.Build

  require Logger

  @directory "assets/ducktory"
  @sources "assets/ducktory/**/*.{js,svelte,ts}"

  def run do
    case FileSystem.start_link(dirs: [Path.expand(@directory)]) do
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
          File.rm(Build.server_bundle_path())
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
    File.rm(Build.server_bundle_path())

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
