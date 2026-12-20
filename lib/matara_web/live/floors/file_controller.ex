defmodule MataraWeb.Floors.FileController do
  use MataraWeb, :controller

  alias Matara.CrossContext
  alias MataraWeb.Rest.FileTransfer

  action_fallback MataraWeb.Rest.V1.FallbackController

  def show(conn, %{"id" => id, "sha256" => sha256}) do
    scope = conn.assigns.current_scope
    FileTransfer.send_download(conn, CrossContext.fetch_floor_file(scope, id, sha256), sha256)
  end
end
