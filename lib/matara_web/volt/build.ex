defmodule MataraWeb.Volt.Build do
  @moduledoc """
  Builds the bundles with Volt: the browser bundle and its Tailwind CSS, and
  the server rendering bundle.
  """

  alias MataraWeb.Volt.Build.LucideIcons
  alias MataraWeb.Volt.Build.ServerResolve
  alias MataraWeb.Volt.Build.SvelteModules
  alias Volt.Plugin.Svelte

  @outdir "priv/svelte"
  @staging Path.join(@outdir, "next")

  def server_bundle_path, do: Application.app_dir(:matara, Path.join(@outdir, "server.js"))

  def build do
    prepare_runtimes()
    browser = Task.async(&Volt.build/0)
    server_result = stage_server_bundle()

    with {:ok, _browser} <- Task.await(browser, :infinity),
         {:ok, _server} <- server_result do
      publish_server_bundle()
    end
  after
    File.rm_rf!(@staging)
  end

  def build_server_bundle do
    with {:ok, bundle} <- stage_server_bundle(),
         :ok <- publish_server_bundle() do
      {:ok, bundle}
    end
  after
    File.rm_rf!(@staging)
  end

  defp prepare_runtimes do
    {:ok, _} = Svelte.compile("prepare.svelte", "", [])
    {:ok, _} = SvelteModules.compile("prepare.svelte.js", "", [], [])
  end

  defp publish_server_bundle do
    File.rename(Path.join(@staging, "server.js"), Path.join(@outdir, "server.js"))
  end

  defp component_css do
    if Application.get_env(:matara, :volt_dev_server, false), do: "injected", else: "external"
  end

  defp stage_server_bundle do
    config = Volt.Config.build()

    Volt.Builder.build(
      entry: "assets/ducktory/server.js",
      outdir: @staging,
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
        {Svelte, generate: :server, css: component_css()},
        {SvelteModules, generate: :server}
      ]
    )
  end
end
