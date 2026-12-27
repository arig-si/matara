defmodule MataraWeb.WorkerApi.V1.FileController do
  use MataraWeb, :controller

  alias Matara.Work
  alias MataraWeb.Rest.FileTransfer

  action_fallback MataraWeb.Rest.V1.FallbackController

  def show(conn, %{"sha256" => sha256}) do
    scope = conn.assigns.current_scope
    file = Work.fetch_input_file(scope, scope.subject_id, sha256)
    FileTransfer.send_download(conn, file, sha256)
  end
end
