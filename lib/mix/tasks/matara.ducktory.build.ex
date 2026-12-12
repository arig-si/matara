defmodule Mix.Tasks.Matara.Ducktory.Build do
  @shortdoc "Builds the Ducktory browser and server rendering bundles"
  @moduledoc false

  use Mix.Task

  @impl true
  def run(_args) do
    Mix.Task.run("compile")
    {:ok, _apps} = Application.ensure_all_started(:volt)

    case MataraWeb.Ducktory.Build.build() do
      :ok -> :ok
      {:error, reason} -> Mix.raise("Ducktory asset build failed: #{inspect(reason)}")
    end
  end
end
