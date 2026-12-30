defmodule MataraWeb.Work.ReturnFileController do
  use MataraWeb, :controller

  alias Matara.Work
  alias MataraWeb.Rest.FileTransfer
  alias MataraWeb.ReturnFiles

  plug :private_response

  def download(conn, params) do
    with {:ok, label, file} <- fetch(conn, params),
         %Plug.Conn{} = response <- FileTransfer.send_private_download(conn, file, label) do
      response
    else
      {:error, :not_found} -> send_resp(conn, 404, "Not found")
    end
  end

  def preview(conn, params) do
    case fetch(conn, params) do
      {:ok, label, file} ->
        case ReturnFiles.preview(label, file) do
          {:markdown, html} ->
            json(conn, %{sanitizedHtml: html})

          {:image, mime, bytes} ->
            conn
            |> put_resp_content_type(mime, nil)
            |> put_resp_header("content-disposition", "inline")
            |> send_resp(200, bytes)

          {:error, :unsupported} ->
            send_resp(conn, 415, "Preview unavailable")

          {:error, :not_found} ->
            send_resp(conn, 404, "Not found")
        end

      {:error, :not_found} ->
        send_resp(conn, 404, "Not found")
    end
  end

  defp private_response(conn, _opts), do: ReturnFiles.private_response(conn)

  defp fetch(conn, %{"id" => id, "attempt" => attempt, "position" => position}) do
    with {:ok, attempt, position} <- ReturnFiles.parse_position(attempt, position) do
      Work.fetch_root_return_file(conn.assigns.current_scope, id, attempt, position)
    end
  end
end
