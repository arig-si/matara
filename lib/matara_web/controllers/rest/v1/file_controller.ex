defmodule MataraWeb.Rest.V1.FileController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.FileTransfer, only: [parse_upload: 2]

  alias Matara.CrossContext
  alias Matara.Floors
  alias Matara.Input
  alias MataraWeb.Rest.Errors
  alias MataraWeb.Rest.FileOperations
  alias MataraWeb.Rest.FileTransfer
  alias MataraWeb.Rest.Operations

  plug :parse_upload when action == :create

  def action(conn, _opts) do
    case Input.parse_uuid(conn.path_params["id"]) do
      {:ok, id} -> apply(__MODULE__, action_name(conn), [conn, conn.assigns.current_scope, id])
      :error -> Errors.invalid(conn, %{id: ["is invalid"]})
    end
  end

  def index(conn, scope, id),
    do: respond(conn, CrossContext.list_floor_files(scope, id, page_params(conn.query_params)))

  def create(conn, scope, id),
    do: respond(conn, Floors.put_file(scope, id, Map.get(conn.body_params, "file")), :created)

  def show(conn, scope, id) do
    sha256 = conn.path_params["sha256"]
    FileTransfer.send_download(conn, CrossContext.get_floor_file(scope, id, sha256), sha256)
  end

  def browser_show(conn, scope, id), do: show(conn, scope, id)

  def open_api_operation(:index) do
    parameters = [FileOperations.floor_id()]
    FileOperations.page(:list_files, parameters, FileOperations.file(), FileOperations.digest())
  end

  def open_api_operation(:create) do
    properties = %{file: FileOperations.binary()}

    FileOperations.upload(
      :put_file,
      [FileOperations.floor_id()],
      FileOperations.file(),
      properties
    )
  end

  def open_api_operation(:show) do
    sha256 = Operations.path_parameter(:sha256, FileOperations.digest(), "Identifier")
    FileOperations.download(:download_file, [FileOperations.floor_id(), sha256])
  end

  def open_api_operation(:browser_show), do: nil
end
