defmodule MataraWeb.Volt.PasswordErrorsTest do
  use ExUnit.Case, async: false

  @moduletag timeout: 600_000

  setup_all do
    outdir = Path.join(Mix.Project.build_path(), "password_errors_test")
    on_exit(fn -> File.rm_rf!(outdir) end)

    {:ok, _} =
      Volt.Builder.build(
        entry: "test/support/js/password_errors.js",
        outdir: outdir,
        name: "password_errors",
        format: :iife,
        hash: false,
        minify: false,
        sourcemap: false,
        code_splitting: false,
        target: to_string(Volt.Config.build().target),
        mode: "production"
      )

    {:ok, runtime} = QuickBEAM.start()
    {:ok, _} = QuickBEAM.eval(runtime, File.read!(Path.join(outdir, "password_errors.js")))
    %{js: runtime}
  end

  test "checks the length and that the two match", ctx do
    check = fn password, confirmation ->
      {:ok, json} = QuickBEAM.call(ctx.js, "check", [password, confirmation])
      JSON.decode!(json)
    end

    long = String.duplicate("a", 72)
    ducks = String.duplicate("🦆", 12)

    assert check.("elevenchars", "elevenchars") == %{"password" => "short"}
    assert check.("twelve chars", "twelve chars") == %{}
    assert check.(long, long) == %{}
    assert check.(long <> "a", long <> "a") == %{"password" => "long"}
    assert check.(ducks, ducks) == %{}

    assert check.(String.duplicate("🦆", 11), String.duplicate("🦆", 11)) == %{
             "password" => "short"
           }

    assert check.(String.duplicate("🇮🇱", 6), String.duplicate("🇮🇱", 6)) == %{}
    assert check.("twelve chars", "") == %{"password_confirmation" => "no"}
  end
end
