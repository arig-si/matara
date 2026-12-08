defmodule MataraWeb.Rest.FilesController do
  use MataraWeb, :controller

  alias Matara.{CrossContext, Floors, Revisions}
  alias Matara.Work.Evented
  alias Matara.Input
  alias MataraWeb.Rest.{Errors, FileOperations}

  @upload_parser Plug.Parsers.init(
                   parsers: [{:multipart, length: 105_906_176}],
                   pass: ["*/*"]
                 )

  action_fallback MataraWeb.Rest.FallbackController

  plug :parse_upload when action in [:put_file, :put_skill]

  defdelegate open_api_operation(action), to: FileOperations, as: :operation

  def action(conn, _opts) do
    with {:ok, id} <- path_id(action_name(conn), conn.path_params["id"]) do
      apply(__MODULE__, action_name(conn), [conn, conn.assigns.current_scope, id])
    else
      _ -> Errors.invalid(conn, %{id: ["is invalid"]})
    end
  end

  defp path_id(:download_input, id) do
    case Evented.parse_work_item_id(id) do
      {:ok, _id} -> {:ok, id}
      :error -> :error
    end
  end

  defp path_id(_action, id), do: Input.parse_uuid(id)

  def list_files(conn, scope, id),
    do: list(conn, CrossContext.list_floor_files(scope, id, page(conn)))

  def list_skills(conn, scope, id), do: list(conn, Revisions.list_skills(scope, id, page(conn)))

  def delete_skill(conn, scope, id) do
    with {:ok, skill} <- Revisions.delete_skill(scope, id, conn.path_params["name"]) do
      json(conn, %{data: skill})
    end
  end

  def put_file(conn, scope, id),
    do: created(conn, Floors.put_file(scope, id, Map.get(conn.body_params, "file")))

  def put_skill(conn, scope, id),
    do:
      created(
        conn,
        Revisions.put_skill(
          scope,
          id,
          Map.get(conn.body_params, "name"),
          Map.get(conn.body_params, "file")
        )
      )

  def download_file(conn, scope, id) do
    sha256 = conn.path_params["sha256"]
    attachment(conn, CrossContext.get_floor_file(scope, id, sha256), sha256)
  end

  def download_input(conn, scope, id) do
    sha256 = conn.path_params["sha256"]
    attachment(conn, Evented.get_input_file(scope, id, sha256), sha256)
  end

  def browser_download(conn, scope, id), do: download_file(conn, scope, id)

  def download_skill(conn, scope, id) do
    name = conn.path_params["name"]
    attachment(conn, Revisions.get_skill(scope, id, name), name <> ".tar.gz")
  end

  defp attachment(conn, {:ok, file}, filename) do
    encoded = URI.encode(filename, &URI.char_unreserved?/1)

    download =
      conn
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_header("etag", ~s("#{file.sha256}"))
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_content_type(file.media_type, nil)
      |> put_resp_header("content-disposition", ~s[attachment; filename="#{encoded}"])
      |> put_resp_header("content-length", Integer.to_string(file.size))

    case Floors.stream_file(file, download, &download_chunk/2) do
      {:ok, %{state: :chunked} = download} ->
        download

      {:ok, download} ->
        send_resp(download, 200, "")

      {:error, :not_found} = error ->
        error

      {:error, reason} ->
        raise File.Error, action: "download File", path: file.sha256, reason: reason
    end
  end

  defp attachment(_conn, {:error, _} = error, _filename), do: error

  defp download_chunk(chunk, conn) do
    conn = if conn.state == :chunked, do: conn, else: send_chunked(conn, 200)

    case chunk(conn, chunk) do
      {:ok, conn} -> {:cont, conn}
      {:error, _reason} -> {:halt, conn}
    end
  end

  defp page(conn), do: Map.take(conn.query_params, ["after", "limit"])

  defp list(conn, result) do
    with {:ok, page} <- result, do: json(conn, page)
  end

  defp created(conn, result) do
    with {:ok, data} <- result, do: conn |> put_status(:created) |> json(%{data: data})
  end

  defp parse_upload(conn, _opts) do
    Plug.Parsers.call(conn, @upload_parser)
  rescue
    _error in [Plug.Parsers.ParseError, Plug.Parsers.BadEncodingError] ->
      conn |> Errors.bad_request() |> halt()

    _error in Plug.Parsers.RequestTooLargeError ->
      conn |> Errors.request_too_large() |> halt()
  end
end
