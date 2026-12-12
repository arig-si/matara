defmodule MataraWeb.Ducktory.Watcher do
  @moduledoc """
  Rebuilds the Ducktory bundles in development when their sources change. Volt's dev
  server is not used: it cannot serve npm packages that ship `.svelte` files.
  """

  alias MataraWeb.Ducktory.Build

  require Logger

  @directories ["assets/ducktory", "lib/matara_web/ducktory"]
  @extensions ~w(.css .ex .heex .js .svelte .ts)

  def run do
    case FileSystem.start_link(dirs: Enum.map(@directories, &Path.expand/1)) do
      {:ok, watcher} -> FileSystem.subscribe(watcher)
      other -> Logger.warning("Ducktory assets will not rebuild on change: #{inspect(other)}")
    end

    build()
    watch()
  end

  defp watch do
    receive do
      {:file_event, _watcher, {path, _events}} ->
        if Path.extname(path) in @extensions do
          settle()
          build()
        end

        watch()
    end
  end

  defp settle do
    receive do
      {:file_event, _watcher, _event} -> settle()
    after
      100 -> :ok
    end
  end

  defp build do
    case Build.build() do
      :ok -> Logger.info("Built the Ducktory assets")
      {:error, reason} -> Logger.error("Ducktory asset build failed: #{inspect(reason)}")
    end
  rescue
    error -> Logger.error(Exception.format(:error, error, __STACKTRACE__))
  end
end
