defmodule MataraWeb.Volt.DevServer do
  @moduledoc """
  Volt's dev server, limited to its own paths. Given every request it would add
  its reload client to each HTML page, including the ones Volt does not build.
  """

  @behaviour Plug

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
    options = Keyword.merge([prefix: @prefix], opts)
    Volt.DevServer.call(conn, Volt.DevServer.init(options))
  end

  def call(conn, _opts), do: conn
end
