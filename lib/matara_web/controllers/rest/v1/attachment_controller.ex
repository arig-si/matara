defmodule MataraWeb.Rest.V1.AttachmentController do
  use MataraWeb.Rest.Controller

  alias Matara.Work
  alias MataraWeb.Rest.Errors
  alias MataraWeb.Rest.FileOperations
  alias MataraWeb.Rest.FileTransfer

  def action(conn, _opts) do
    id = conn.path_params["id"]

    case Work.parse_work_item_id(id) do
      {:ok, _id} -> apply(__MODULE__, action_name(conn), [conn, conn.assigns.current_scope, id])
      :error -> Errors.invalid(conn, %{id: ["is invalid"]})
    end
  end

  def show(conn, scope, id) do
    sha256 = conn.path_params["sha256"]
    FileTransfer.send_download(conn, Work.get_input_file(scope, id, sha256), sha256)
  end

  def open_api_operation(:show),
    do: FileOperations.download(:download_input, :sha256, FileOperations.digest())
end
