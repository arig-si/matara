defmodule MataraWeb.WorkerApi.V1.AttachmentController do
  use MataraWeb.Rest.Controller

  alias Matara.Work
  alias MataraWeb.Rest.FileOperations
  alias MataraWeb.Rest.FileTransfer

  def show(conn, scope, _params) do
    sha256 = conn.path_params["sha256"]

    FileTransfer.send_download(
      conn,
      Work.get_input_file(scope, scope.subject_id, sha256),
      sha256
    )
  end

  def open_api_operation(:show),
    do: FileOperations.download(:download_input, :sha256, FileOperations.digest())
end
