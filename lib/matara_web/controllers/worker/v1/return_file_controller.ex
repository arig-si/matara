defmodule MataraWeb.Worker.V1.ReturnFileController do
  use MataraWeb, :controller

  import MataraWeb.Rest.FileTransfer, only: [parse_upload: 2]

  alias Matara.Work
  alias MataraWeb.Rest.Errors
  alias MataraWeb.Rest.FileTransfer
  alias MataraWeb.ReturnFiles

  action_fallback MataraWeb.Rest.V1.FallbackController
  plug :parse_upload, :single when action == :create

  def create(conn, _params) do
    case conn.body_params do
      %{"file" => %Plug.Upload{} = upload} = body when map_size(body) == 1 ->
        with {:ok, sha256} <- Work.stage_return_upload(conn.assigns.current_scope, upload) do
          conn
          |> ReturnFiles.private_response()
          |> put_status(:created)
          |> json(%{file_sha256: sha256})
        end

      _ ->
        Errors.bad_request(conn)
    end
  end

  def show(conn, %{"child_id" => id, "attempt" => attempt, "position" => position}) do
    conn = ReturnFiles.private_response(conn)
    scope = conn.assigns.current_scope

    with {:ok, attempt, position} <- ReturnFiles.parse_position(attempt, position),
         {:ok, label, file} <- Work.fetch_child_return_file(scope, id, attempt, position),
         %Plug.Conn{} = response <- FileTransfer.send_private_download(conn, file, label) do
      response
    else
      {:error, :not_found} -> Errors.context(conn, :not_found)
    end
  end
end
