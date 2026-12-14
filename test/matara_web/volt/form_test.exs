defmodule MataraWeb.Volt.FormTest do
  use ExUnit.Case, async: false

  alias MataraWeb.Volt.Build.ServerResolve
  alias MataraWeb.Volt.Build.SvelteModules

  @moduletag timeout: 600_000

  setup_all do
    outdir = Path.join(Mix.Project.build_path(), "form_test")
    on_exit(fn -> File.rm_rf!(outdir) end)
    config = Volt.Config.build()

    {:ok, _} =
      Volt.Builder.build(
        entry: "test/support/js/form.js",
        outdir: outdir,
        name: "form",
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

    {:ok, js} = QuickBEAM.start()
    {:ok, _} = QuickBEAM.eval(js, File.read!(Path.join(outdir, "form.js")))
    %{js: js}
  end

  test "sends nothing on change unless the field is listed", ctx do
    typed = [["set", "password", "quack quack"], ["set", "email", "drake@pond.example"]]

    assert run(ctx, nil, typed) == []

    assert run(ctx, ["email"], typed) == [
             ["change", %{"email" => "drake@pond.example"}]
           ]
  end

  test "does not submit while a check fails", ctx do
    assert run(ctx, nil, [["set", "password", "ab"], ["submit"], ["read", "password"]]) ==
             [["value", "ab", "short"]]

    assert [["submit", %{"password" => "abc"}]] =
             run(ctx, nil, [["set", "password", "abc"], ["submit"]])
  end

  test "keeps what was typed when the props change", ctx do
    steps = [
      ["set", "email", "drake@pond.example"],
      ["props", "other@pond.example"],
      ["read", "email"]
    ]

    assert run(ctx, nil, steps) == [["value", "drake@pond.example", nil]]
  end

  defp run(ctx, sends, steps) do
    {:ok, json} = QuickBEAM.call(ctx.js, "run", [sends, steps])
    JSON.decode!(json)
  end
end
