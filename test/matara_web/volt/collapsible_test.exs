defmodule MataraWeb.Volt.CollapsibleTest do
  use ExUnit.Case, async: false

  alias MataraWeb.Volt.Build.ServerResolve
  alias MataraWeb.Volt.Build.SvelteModules

  @moduletag timeout: 600_000

  setup_all do
    outdir = Path.join(Mix.Project.build_path(), "collapsible_test")
    on_exit(fn -> File.rm_rf!(outdir) end)
    config = Volt.Config.build()

    {:ok, _} =
      Volt.Builder.build(
        entry: "test/support/js/collapsible.js",
        outdir: outdir,
        name: "collapsible",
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
          ServerResolve,
          {Volt.Plugin.Svelte, generate: :server},
          {SvelteModules, generate: :server}
        ]
      )

    %{bundle: File.read!(Path.join(outdir, "collapsible.js"))}
  end

  test "is left to open and close itself when `open` is not passed", %{bundle: bundle} do
    {:ok, js} = QuickBEAM.start()
    {:ok, _} = QuickBEAM.eval(js, bundle)
    {:ok, html} = QuickBEAM.call(js, "run", [])

    assert html =~ ~s(aria-expanded="true")
    assert html =~ "The rest of it"
  end
end
