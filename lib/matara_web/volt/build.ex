defmodule MataraWeb.Volt.Build do
  @moduledoc """
  Builds the bundles with Volt: the browser bundle and its Tailwind CSS, and
  the server rendering bundle.
  """

  alias MataraWeb.Volt.Build.LucideIcons
  alias MataraWeb.Volt.Build.ServerResolve
  alias MataraWeb.Volt.Build.SvelteModules

  @outdir "priv/svelte"

  def server_bundle_path, do: Application.app_dir(:matara, Path.join(@outdir, "server.js"))

  def build do
    with {:ok, _browser} <- Volt.build(),
         {:ok, _server} <- build_server_bundle() do
      :ok
    end
  end

  def build_server_bundle do
    staging = Path.join(@outdir, "next")

    with {:ok, bundle} <- build_server_bundle_in(staging),
         :ok <-
           File.rename(Path.join(staging, "server.js"), Path.join(@outdir, "server.js")) do
      File.rm_rf!(staging)
      {:ok, bundle}
    end
  end

  defp component_css do
    if Application.get_env(:matara, :volt_dev_server, false), do: "injected", else: "external"
  end

  defp build_server_bundle_in(outdir) do
    config = Volt.Config.build()

    Volt.Builder.build(
      entry: "assets/ducktory/server.js",
      outdir: outdir,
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
        {Volt.Plugin.Svelte, generate: :server, css: component_css()},
        {SvelteModules, generate: :server}
      ]
    )
  end
end
