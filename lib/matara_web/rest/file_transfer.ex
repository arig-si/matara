defmodule MataraWeb.Rest.FileTransfer do
  @moduledoc false

  import Plug.Conn

  alias Matara.Floors
  alias MataraWeb.Rest.Errors

  @multipart_limit 105_906_176
  @upload_parser Plug.Parsers.init(
                   parsers: [{:multipart, length: @multipart_limit}],
                   pass: ["*/*"]
                 )
  @return_parser Plug.Parsers.init(
                   parsers: [{:multipart, length: @multipart_limit, max_params: 1}],
                   pass: ["*/*"]
                 )

  def parse_upload(conn, opts) do
    parser = if opts == :single, do: @return_parser, else: @upload_parser
    Plug.Parsers.call(conn, parser)
  rescue
    _error in [Plug.Parsers.ParseError, Plug.Parsers.BadEncodingError] ->
      conn |> Errors.bad_request() |> halt()

    _error in Plug.Parsers.RequestTooLargeError ->
      conn |> Errors.request_too_large() |> halt()
  end

  def send_private_download(conn, file, label) do
    filename =
      label
      |> String.split(["/", "\\"])
      |> List.last()
      |> String.replace(~r/\p{C}/u, "")
      |> String.trim()
      |> String.byte_slice(0, 255)

    filename = if filename in ["", ".", ".."], do: "download", else: filename

    download(conn, %{file | media_type: "application/octet-stream"}, filename, :private)
  end

  def send_download(conn, {:ok, file}, filename), do: download(conn, file, filename, :generic)
  def send_download(_conn, {:error, _} = error, _filename), do: error

  defp download(conn, file, filename, access) do
    encoded = URI.encode(filename, &URI.char_unreserved?/1)

    download =
      conn
      |> put_resp_header("cache-control", cache_control(access))
      |> put_resp_header("etag", ~s("#{file.sha256}"))
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_content_type(file.media_type, nil)
      |> put_resp_header("content-disposition", disposition(access, encoded))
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

  defp cache_control(:private), do: "private, no-store"
  defp cache_control(:generic), do: "no-store"

  defp disposition(:private, encoded),
    do: ~s[attachment; filename="#{encoded}"; filename*=UTF-8''#{encoded}]

  defp disposition(:generic, encoded), do: ~s[attachment; filename="#{encoded}"]

  defp download_chunk(chunk, conn) do
    conn = if conn.state == :chunked, do: conn, else: send_chunked(conn, 200)

    case chunk(conn, chunk) do
      {:ok, conn} -> {:cont, conn}
      {:error, _reason} -> {:halt, conn}
    end
  end
end
