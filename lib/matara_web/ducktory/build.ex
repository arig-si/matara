defmodule MataraWeb.Ducktory.Build do
  @moduledoc """
  Builds the Ducktory bundles with Volt: the browser bundle and its Tailwind CSS, and
  the server rendering bundle.
  """

  alias MataraWeb.Ducktory.Build.LucideIcons
  alias MataraWeb.Ducktory.Build.ServerResolve
  alias MataraWeb.Ducktory.Build.SvelteModules

  @outdir "priv/svelte"

  def server_bundle_path, do: Application.app_dir(:matara, Path.join(@outdir, "server.js"))

  def build do
    with {:ok, _browser} <- Volt.build(),
         {:ok, _server} <- build_server_bundle() do
      :ok
    end
  end

  defp build_server_bundle do
    config = Volt.Config.build()

    Volt.Builder.build(
      entry: "assets/ducktory/server.js",
      outdir: @outdir,
      name: "server",
      format: :iife,
      hash: false,
      minify: false,
      sourcemap: false,
      code_splitting: false,
      target: to_string(config.target),
      aliases: config.aliases,
      resolve_dirs: config.resolve_dirs,
      mode: "production",
      plugins: [
        LucideIcons,
        ServerResolve,
        {Volt.Plugin.Svelte, generate: :server},
        {SvelteModules, generate: :server}
      ]
    )
  end
end
