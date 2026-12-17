defmodule Matara.Repositories.GitStorage.Disk do
  @moduledoc false

  @behaviour Matara.Repositories.GitStorage

  import Plug.Conn

  alias Exile.Process, as: GitProcess
  alias Matara.Environment
  alias Matara.Repositories.GitStorage

  @chunk_size 65_536
  @git_timeout 60_000
  @exit_timeout 5_000

  @impl true
  def create(repository, persist) do
    path = path(repository)

    with :ok <- File.mkdir_p(Path.dirname(path)),
         :ok <- File.mkdir(path) do
      try do
        with {:ok, _} <-
               GitStorage.git(["init", "--bare", "--initial-branch=main", "--template=", path]),
             do: persist.()
      else
        {:ok, _} = result ->
          result

        {:error, _} = error ->
          File.rm_rf!(path)
          error
      catch
        kind, reason ->
          File.rm_rf!(path)
          :erlang.raise(kind, reason, __STACKTRACE__)
      end
    else
      {:error, reason} -> {:error, reason |> :file.format_error() |> to_string()}
    end
  end

  @impl true
  def bundle(repository, dir), do: GitStorage.bundle_all(path(repository), repository, dir)

  @impl true
  def serve(conn, repository, service, :advertise) do
    backend(conn, repository, "/info/refs", "service=git-" <> service, "")
  end

  def serve(conn, repository, service, :rpc) do
    if get_req_header(conn, "content-type") == ["application/x-git-#{service}-request"] and
         get_req_header(conn, "content-encoding") in [[], ["gzip"]] do
      case get_req_header(conn, "content-length") do
        [] -> backend(conn, repository, "/git-" <> service, "", "")
        [length] -> backend(conn, repository, "/git-" <> service, "", length)
        _ -> plain(conn, 400, "Could not read git request")
      end
    else
      plain(conn, 415, "Unsupported git request content type or encoding")
    end
  end

  defp backend(conn, repository, suffix, query, length) do
    path = path(repository)

    env = [
      {"GIT_PROJECT_ROOT", Path.dirname(path)},
      {"GIT_HTTP_EXPORT_ALL", "1"},
      {"HTTP_GIT_PROTOCOL", ""},
      {"GIT_PROTOCOL", List.first(get_req_header(conn, "git-protocol"), "")},
      {"REMOTE_USER", "matara"},
      {"REQUEST_METHOD", conn.method},
      {"PATH_INFO", "/" <> Path.basename(path) <> suffix},
      {"QUERY_STRING", query},
      {"CONTENT_LENGTH", length},
      {"CONTENT_TYPE", List.first(get_req_header(conn, "content-type"), "")},
      {"HTTP_CONTENT_ENCODING", List.first(get_req_header(conn, "content-encoding"), "")}
    ]

    case start_git(env) do
      {:ok, git} -> serve_git(conn, git, suffix == "/info/refs")
      {:error, _} -> plain(conn, 500, "Could not start git")
    end
  end

  defp start_git(env) do
    # Exile links before its asynchronous spawn. Keep startup failures local to Git.
    trapping? = Process.flag(:trap_exit, true)

    try do
      with {:ok, %{pid: pid}} = result <- GitProcess.start_link(["git", "http-backend"], env: env) do
        Process.unlink(pid)

        receive do
          {:EXIT, ^pid, _} -> :ok
        after
          0 -> :ok
        end

        result
      end
    after
      Process.flag(:trap_exit, trapping?)
    end
  end

  defp serve_git(conn, git, advertise?) do
    case receive_request(conn, git, advertise?) do
      {:ok, conn, body} -> send_body(conn, git, body)
      {:error, conn, status, message} -> plain(conn, status, message)
    end
  catch
    kind, reason ->
      await_git(git)
      :erlang.raise(kind, reason, __STACKTRACE__)
  else
    response -> finish(response, await_git(git))
  end

  defp receive_request(conn, git, advertise?) do
    with {:ok, conn, body} <- read_cgi(conn, git, ""),
         {:ok, conn} <- stream_request(conn, git, advertise?),
         do: {:ok, conn, body}
  after
    pipe_io(git, fn -> GitProcess.close_stdin(git) end)
  end

  defp stream_request(conn, _git, true), do: {:ok, conn}

  defp stream_request(conn, git, false) do
    case read_body(conn, length: @chunk_size, read_length: @chunk_size) do
      {:ok, "", conn} ->
        {:ok, conn}

      {status, bytes, conn} when status in [:ok, :more] ->
        case pipe_io(git, fn -> GitProcess.write(git, bytes) end) do
          :ok when status == :more -> stream_request(conn, git, false)
          :ok -> {:ok, conn}
          {:error, :epipe} -> {:ok, conn}
          {:error, _} -> {:error, conn, 500, "Could not write git request"}
        end

      {:error, _} ->
        {:error, conn, 400, "Could not read git request"}
    end
  end

  defp read_cgi(conn, git, bytes) do
    case :erlang.decode_packet(:httph_bin, bytes, packet_size: @chunk_size) do
      {:ok, :http_eoh, body} ->
        {:ok, conn, body}

      {:ok, {:http_header, _, "Status", _, <<status::binary-size(3), _::binary>>}, rest} ->
        read_cgi(put_status(conn, String.to_integer(status)), git, rest)

      {:ok, {:http_header, _, name, _, value}, rest} ->
        conn = put_resp_header(conn, name |> to_string() |> String.downcase(), value)
        read_cgi(conn, git, rest)

      {:more, _} ->
        case read_git(git) do
          {:ok, data} -> read_cgi(conn, git, bytes <> data)
          _ -> {:error, conn, 500, "Could not start git"}
        end

      _ ->
        {:error, conn, 500, "Git returned an invalid response"}
    end
  end

  defp send_body(conn, git, "") do
    case read_git(git) do
      {:ok, bytes} -> send_body(conn, git, bytes)
      :eof -> conn
      {:error, _} -> finish(conn, :error)
    end
  end

  defp send_body(conn, git, bytes) do
    conn = if conn.state == :chunked, do: conn, else: send_chunked(conn, conn.status || 200)

    case chunk(conn, bytes) do
      {:ok, conn} -> send_body(conn, git, "")
      {:error, _} -> conn
    end
  end

  defp finish(%{state: state} = conn, _) when state in [:chunked, :sent], do: conn
  defp finish(conn, {:ok, 0}), do: send_resp(conn, conn.status || 200, "")
  defp finish(conn, _), do: plain(conn, conn.status || 500, "Git could not serve the request")

  defp read_git(git), do: pipe_io(git, fn -> GitProcess.read(git, @chunk_size) end)

  # Exile's watcher reaps the command when its server dies.
  defp pipe_io(git, operation) do
    {:ok, timer} = :timer.kill_after(@git_timeout, git.pid)

    try do
      operation.()
    catch
      :exit, reason -> {:error, reason}
    after
      :timer.cancel(timer)
    end
  end

  defp await_git(git) do
    GitProcess.await_exit(git, @exit_timeout)
  catch
    :exit, reason ->
      Process.exit(git.pid, :kill)
      Process.demonitor(git.monitor_ref, [:flush])
      {:error, reason}
  end

  defp plain(conn, status, text),
    do: conn |> put_resp_content_type("text/plain") |> send_resp(status, text)

  defp path(repository), do: Path.join([Environment.data_dir(), "git", repository.id <> ".git"])
end
