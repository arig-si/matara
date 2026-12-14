defmodule MataraWeb.Volt.CardFormsTest do
  use ExUnit.Case, async: false

  alias MataraWeb.Volt.Build.ServerResolve
  alias MataraWeb.Volt.Build.SvelteModules

  @moduletag timeout: 600_000

  setup_all do
    outdir = Path.join(Mix.Project.build_path(), "card_forms_test")
    on_exit(fn -> File.rm_rf!(outdir) end)
    config = Volt.Config.build()

    {:ok, _} =
      Volt.Builder.build(
        entry: "test/support/js/card_forms.js",
        outdir: outdir,
        name: "card_forms",
        format: :iife,
        hash: false,
        minify: false,
        sourcemap: false,
        code_splitting: false,
        target: to_string(config.target),
        aliases: config.aliases,
        resolve_dirs: config.resolve_dirs,
        mode: "production",
        plugins: [ServerResolve, {SvelteModules, generate: :server}]
      )

    %{bundle: File.read!(Path.join(outdir, "card_forms.js"))}
  end

  setup %{bundle: bundle} do
    {:ok, runtime} = QuickBEAM.start()
    {:ok, _} = QuickBEAM.eval(runtime, bundle)
    %{js: runtime}
  end

  test "keeps what was written, and shows nothing while its card is on the page", ctx do
    assert ["", "Yes", []] =
             run(ctx, [
               ["value", "reply"],
               ["write", "reply", "Your reply", "Yes"],
               ["value", "reply"],
               ["lost", ["f1"]]
             ])
  end

  test "keeps a draft for its own round, and starts the next round clean", ctx do
    assert ["New", "Ship it", "New"] =
             run(ctx, [
               ["card", "pushed-back-1"],
               ["write", "title", "Title", "New"],
               ["value", "title", "Ship it"],
               ["card", "pushed-back-2"],
               ["value", "title", "Ship it"],
               ["card", "pushed-back-1"],
               ["value", "title", "Ship it"]
             ])
  end

  test "gives one notice with every written field once the card is gone", ctx do
    assert [[notice], []] =
             run(ctx, [
               ["write", "reply", "Your reply", "Yes"],
               ["write", "title", "Title", "New"],
               ["write", "request", "Request", "  "],
               ["lost", []],
               ["discard"],
               ["lost", []]
             ])

    assert %{
             "id" => "f1",
             "title" => "Not sent",
             "why" => "It closed",
             "fields" => [
               %{"label" => "Your reply", "text" => "Yes"},
               %{"label" => "Title", "text" => "New"}
             ]
           } = notice
  end

  test "forgets what was sent and keeps what was refused", ctx do
    assert ["Yes", ""] =
             run(ctx, [
               ["write", "reply", "Your reply", "Yes"],
               ["submit", false],
               ["value", "reply"],
               ["submit", true],
               ["value", "reply"]
             ])
  end

  test "sends once while a send is under way, and reports nothing lost meanwhile", ctx do
    assert [true, [], false, []] =
             run(ctx, [
               ["write", "reply", "Your reply", "Yes"],
               ["hold"],
               ["busy"],
               ["again"],
               ["lost", []],
               ["release", true],
               ["busy"],
               ["lost", []]
             ])
  end

  defp run(ctx, steps) do
    {:ok, json} = QuickBEAM.call(ctx.js, "run", [steps])
    JSON.decode!(json)
  end
end
