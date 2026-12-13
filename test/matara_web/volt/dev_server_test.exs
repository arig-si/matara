defmodule MataraWeb.Volt.DevServerTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias MataraWeb.Volt.DevServer
  alias MataraWeb.Volt.DevServer.SourcePackages
  alias Volt.HMR.Errors
  alias Volt.JS.Vendor

  @options [
    watch: false,
    aliases: %{"@ducktory/components" => "assets/ducktory/playground/components.js"}
  ]

  setup do
    on_exit(fn -> SourcePackages.clear_unresolved(:default) end)
  end

  @tag timeout: 180_000
  test "serves every module the development entry imports" do
    {served, failed} = walk([{DevServer.script_path(), :static}], MapSet.new(), [])

    assert failed == []
    assert Enum.any?(served, &(&1 =~ "volt-package-" and &1 =~ ".svelte"))
    assert Enum.any?(served, &(&1 =~ "/dev-assets/playground/Playground.svelte"))
  end

  test "an import nothing resolves fails, naming the import and its importer" do
    for specifier <- ["no-such-package", "node:fs"] do
      {:ok, module} = SourcePackages.resolve(specifier, Path.expand("assets/ducktory/app.js"))
      url = "/@volt/virtual/" <> Vendor.encode_specifier(module)

      log = capture_log(fn -> assert get(url).status == 500 end)

      message = ~s(Cannot resolve "#{specifier}", imported by assets/ducktory/app.js)
      assert log =~ message
      assert Enum.any?(Errors.list(:default), &(&1.message == message))
    end

    get(DevServer.script_path())

    assert Errors.list(:default) == []
  end

  defp get(url), do: :get |> Plug.Test.conn(url) |> DevServer.call(@options)

  defp walk([], served, failed), do: {served, failed}

  defp walk([{url, kind} | rest], served, failed) do
    if MapSet.member?(served, url) or optional_builtin?(url, kind) do
      walk(rest, served, failed)
    else
      conn = get(url)
      served = MapSet.put(served, url)

      case conn.status == 200 and imports(url, conn.resp_body) do
        {:ok, imports} -> walk(imports ++ rest, served, failed)
        _ -> walk(rest, served, [{conn.status, url} | failed])
      end
    end
  end

  defp imports(url, code) do
    with {:ok, imports} <- OXC.select(code, "module.js", :import_sources) do
      {:ok, Enum.map(imports, &{absolute(&1.specifier, url), &1.type})}
    end
  end

  defp absolute("." <> _ = specifier, url), do: Path.expand(specifier, Path.dirname(url))
  defp absolute(specifier, _url), do: specifier

  defp optional_builtin?("/@volt/virtual/" <> encoded, :dynamic) do
    case encoded |> Vendor.decode_specifier() |> SourcePackages.unresolved_import() do
      %{specifier: "node:" <> _} -> true
      _ -> false
    end
  end

  defp optional_builtin?(_url, _kind), do: false
end
