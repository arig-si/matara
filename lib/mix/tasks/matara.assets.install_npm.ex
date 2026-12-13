defmodule Mix.Tasks.Matara.Assets.InstallNpm do
  @shortdoc "Installs the npm packages in assets/ from the lockfile, without Node.js"
  @moduledoc false

  use Mix.Task

  @impl true
  def run(_args) do
    {:ok, _apps} = Application.ensure_all_started(:req)

    case File.cd!("assets", fn -> NPM.install(frozen: true) end) do
      :ok -> :ok
      {:error, reason} -> Mix.raise("npm install failed: #{inspect(reason)}")
    end
  end
end
