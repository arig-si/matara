defmodule MataraWeb.Volt.DevServer do
  @moduledoc """
  Volt's dev server, limited to its own paths. Given every request it would add
  its reload client to each HTML page, including the ones Volt does not build.
  """

  @behaviour Plug

  alias MataraWeb.Volt.Build.LucideIcons
  alias MataraWeb.Volt.Build.SvelteModules
  alias MataraWeb.Volt.DevServer.SourcePackages

  @prefix "/dev-assets"
  @client "/@volt/client.js"

  def client_path, do: @client
  def script_path, do: @prefix <> "/app.js"
  def stylesheet_path, do: @prefix <> "/tailwind.css"

  @impl true
  def init(opts), do: opts

  @impl true
  def call(%Plug.Conn{path_info: [first | _]} = conn, opts)
      when first in ["dev-assets", "@volt", "@vendor"] do
    config = Volt.DevServer.init(Keyword.merge(options(), opts))

    if conn.request_path == script_path(), do: SourcePackages.clear_unresolved(config.session)

    conn
    |> Plug.Conn.register_before_send(&cache_package_module/1)
    |> Volt.DevServer.call(config)
  end

  def call(conn, _opts), do: conn

  defp cache_package_module(%{status: 200} = conn) do
    if SourcePackages.cacheable?(conn.request_path),
      do: Plug.Conn.put_resp_header(conn, "cache-control", "max-age=31536000, immutable"),
      else: conn
  end

  defp cache_package_module(conn), do: conn

  defp options do
    [
      root: "assets/ducktory",
      prefix: @prefix,
      plugins: [LucideIcons, SourcePackages, SvelteModules, {Volt.Plugin.Svelte, css: "injected"}]
    ]
  end
end
