defmodule MataraWeb.WorkerApi.V1.AttachmentController do
  use MataraWeb.Rest.Controller

  alias Matara.Work
  alias MataraWeb.Rest.FileOperations
  alias MataraWeb.Rest.FileTransfer
  alias MataraWeb.Rest.Operations

  def show(conn, scope, _params) do
    sha256 = conn.path_params["sha256"]

    FileTransfer.send_download(
      conn,
      Work.fetch_input_file(scope, scope.subject_id, sha256),
      sha256
    )
  end

  def open_api_operation(:show) do
    sha256 = Operations.path_parameter(:sha256, FileOperations.digest(), "Identifier")
    FileOperations.download(:download_input, [sha256])
  end
end
