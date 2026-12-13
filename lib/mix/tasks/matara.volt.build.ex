defmodule Mix.Tasks.Matara.Volt.Build do
  @shortdoc "Builds the Svelte browser and server rendering bundles"
  @moduledoc false

  use Mix.Task

  @impl true
  def run(_args) do
    Mix.Task.run("compile")
    {:ok, _apps} = Application.ensure_all_started(:volt)

    case MataraWeb.Volt.Build.build() do
      :ok -> :ok
      {:error, reason} -> Mix.raise("Svelte asset build failed: #{inspect(reason)}")
    end
  end
end
