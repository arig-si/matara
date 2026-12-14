defmodule MataraWeb.Volt.DevServerTest do
  use ExUnit.Case, async: false

  alias MataraWeb.Volt.DevServer

  @tag timeout: 600_000
  test "serves every module the development entry imports, with one Svelte runtime" do
    # Share one session so Volt scans for vendor imports once for the whole walk.
    options = [
      watch: false,
      session_supervisor: start_supervised!(Volt.Dev.Session.Supervisor),
      aliases: %{"@ducktory/components" => "assets/ducktory/playground/components.js"}
    ]

    {modules, failed} = walk([DevServer.script_path()], %{}, [], options)

    assert failed == []
    assert Enum.count(modules, fn {_url, code} -> code =~ "function create_effect(" end) == 1
  end

  defp walk([], modules, failed, _options), do: {modules, failed}

  defp walk([url | rest], modules, failed, options) when is_map_key(modules, url),
    do: walk(rest, modules, failed, options)

  defp walk([url | rest], modules, failed, options) do
    conn = :get |> Plug.Test.conn(url) |> DevServer.call(options)
    modules = Map.put(modules, url, conn.resp_body)

    with 200 <- conn.status,
         {:ok, imports} <- OXC.select(conn.resp_body, "module.js", :import_sources) do
      {next, bare} = imports |> Enum.reject(&optional_builtin?/1) |> urls(url)
      walk(next ++ rest, modules, Enum.map(bare, &{&1, url}) ++ failed, options)
    else
      _ -> walk(rest, modules, [{conn.status, url} | failed], options)
    end
  end

  defp urls(imports, importer) do
    imports
    |> Enum.map(fn
      %{specifier: "." <> _ = specifier} -> Path.expand(specifier, Path.dirname(importer))
      %{specifier: specifier} -> specifier
    end)
    |> Enum.split_with(&String.starts_with?(&1, "/"))
  end

  defp optional_builtin?(%{specifier: "node:" <> _, type: :dynamic}), do: true
  defp optional_builtin?(_import), do: false
end
