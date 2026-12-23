defmodule Matara.Repositories.GitStorage.Walgit do
  @moduledoc false
  @behaviour Matara.Repositories.GitStorage

  import Plug.Conn

  alias Matara.Repositories.GitStorage
  alias Req.Request

  @create_timeout to_timeout(minute: 1)
  @chunk_size 65_536
  @request_headers ~w(content-type content-encoding content-length accept accept-encoding user-agent git-protocol)
  @excluded_response_headers ~w(connection keep-alive proxy-connection proxy-authenticate
                                proxy-authorization te trailer transfer-encoding upgrade server)

  @impl true
  def create(repository, persist) do
    task =
      Task.async(fn ->
        [url: url(repository), receive_timeout: @create_timeout] |> request() |> Req.put()
      end)

    case Task.yield(task, @create_timeout) || Task.shutdown(task, :brutal_kill) do
      {:ok, {:ok, %{status: status}}} when status in [200, 201, 409] ->
        # A retry may find the repository after creation succeeded but recording it failed.
        persist.()

      {:ok, {:ok, %{status: status}}} ->
        {:error, "walgit returned HTTP #{status}"}

      {:ok, {:error, _}} ->
        {:error, "Could not contact walgit"}

      nil ->
        {:error, "walgit creation timed out"}
    end
  end

  @impl true
  def serve(conn, repository, service, mode) do
    {method, suffix, body} =
      case mode do
        :advertise -> {:get, "/info/refs", nil}
        :rpc -> {:post, "/git-" <> service, &read_body_chunk/1}
      end

    upstream = URI.parse(url(repository) <> ".git" <> suffix)
    query = if conn.query_string == "", do: nil, else: conn.query_string

    {request, response} =
      [
        method: method,
        url: %{upstream | query: query},
        body: body,
        headers: Enum.filter(conn.req_headers, fn {name, _} -> name in @request_headers end),
        into: &write_response_chunk/2,
        receive_timeout: :infinity
      ]
      |> request()
      |> Request.put_private(:git_conn, conn)
      |> Req.run()

    conn = Request.get_private(request, :git_conn)

    case response do
      _ when is_map_key(request.private, :git_body_error) ->
        plain(conn, 400, "Could not read git request")

      %Req.Response{status: 404} ->
        plain(
          conn,
          404,
          "Work Order #{repository.work_order_id} has no Repository #{repository.name}"
        )

      %Req.Response{} when conn.state == :chunked ->
        conn

      %Req.Response{status: status, headers: headers} ->
        conn |> copy_headers(headers) |> send_resp(status, "")

      _error when conn.state == :chunked ->
        raise "walgit response ended before it was complete"

      _error ->
        plain(conn, 502, "Could not contact walgit")
    end
  end

  defp read_body_chunk(%{private: %{git_body_done: true}} = request), do: {:done, request}

  defp read_body_chunk(request) do
    conn = Request.get_private(request, :git_conn)

    case read_body(conn, length: @chunk_size, read_length: @chunk_size) do
      {:ok, "", conn} ->
        {:done, Request.put_private(request, :git_conn, conn)}

      {status, bytes, conn} when status in [:ok, :more] ->
        request = Request.put_private(request, :git_conn, conn)

        request =
          if status == :ok, do: Request.put_private(request, :git_body_done, true), else: request

        {:data, bytes, request}

      {:error, _} ->
        {:halt, Request.put_private(request, :git_body_error, true)}
    end
  end

  defp write_response_chunk({:data, _}, {_request, %{status: 404}} = acc), do: {:halt, acc}

  defp write_response_chunk({:data, bytes}, {request, response}) do
    conn = Request.get_private(request, :git_conn)

    conn =
      if conn.state == :chunked do
        conn
      else
        conn
        |> copy_headers(response.headers)
        |> preserve_stream_encoding()
        |> send_chunked(response.status)
      end

    case chunk(conn, bytes) do
      {:ok, conn} -> {:cont, {Request.put_private(request, :git_conn, conn), response}}
      {:error, _} -> {:halt, {Request.put_private(request, :git_conn, conn), response}}
    end
  end

  defp copy_headers(conn, headers) do
    connection_headers =
      headers
      |> Map.get("connection", [])
      |> Enum.flat_map(&Plug.Conn.Utils.list/1)
      |> Enum.map(&String.downcase/1)

    headers =
      for {name, values} <- headers,
          name not in @excluded_response_headers and name not in connection_headers,
          not String.starts_with?(name, "x-walgit"),
          value <- values,
          do: {name, value}

    conn = Enum.reduce(headers, conn, fn {name, _}, conn -> delete_resp_header(conn, name) end)
    prepend_resp_headers(conn, headers)
  end

  defp preserve_stream_encoding(conn) do
    # An identity stream with no declared length is eligible for server compression.
    if get_resp_header(conn, "content-encoding") == [] and
         get_resp_header(conn, "content-length") == [] do
      prepend_resp_headers(conn, [{"cache-control", "no-transform"}])
    else
      conn
    end
  end

  @impl true
  def bundle(repository, dir) do
    url = url(repository) <> ".git"
    mirror = Path.join(dir, repository.id <> ".git")

    args = [
      "--kill-after=5s",
      "15m",
      "git",
      "--config-env=http.#{url}.extraHeader=MATARA_WALGIT_AUTHORIZATION",
      "-c",
      "http.followRedirects=false",
      "clone",
      "--mirror",
      "--quiet",
      url,
      mirror
    ]

    try do
      case System.cmd("timeout", args,
             env: [{"MATARA_WALGIT_AUTHORIZATION", "Authorization: Bearer " <> token()}],
             stderr_to_stdout: true
           ) do
        {_, 0} -> GitStorage.bundle_all(mirror, repository, dir)
        {_, status} when status in [124, 137] -> {:error, "walgit mirror clone timed out"}
        {_, _} -> {:error, "Could not clone Repository from walgit"}
      end
    rescue
      error in ErlangError -> {:error, Exception.message(error)}
    after
      File.rm_rf(mirror)
    end
  end

  defp request(options) do
    Req.new(options, auth: {:bearer, token()}, redirect: false, retry: false, raw: true)
  end

  defp url(repository),
    do:
      config(:url) <>
        "/#{TypeID.uuid(repository.floor_id)}/#{repository.work_order_id}.#{repository.name}"

  defp token, do: config(:token)
  defp config(key), do: :matara |> Application.fetch_env!(__MODULE__) |> Keyword.fetch!(key)

  defp plain(conn, status, text),
    do: conn |> put_resp_content_type("text/plain") |> send_resp(status, text)
end
