defmodule Matara.Files.Storage.S3 do
  @moduledoc false
  @behaviour Matara.Files.Storage

  alias Matara.Files.Storage
  alias Matara.Files.Upload
  alias Matara.Repo

  @publish_timeout to_timeout(minute: 2)

  @impl true
  def with_uploads(uploads, [{:defer_publish, true} | config], record) do
    with {:ok, measured} <- Upload.map_uploads(uploads, &Storage.measure/1) do
      record.({measured, &bounded_put(&1, config)})
    end
  end

  def with_uploads(uploads, config, record) do
    with {:ok, measured} <- Upload.map_uploads(uploads, &Storage.measure/1) do
      digests = measured |> Enum.map(& &1.metadata.sha256) |> Enum.uniq() |> Enum.sort()

      Repo.checkout(
        fn ->
          with_upload_locks(digests, fn ->
            with {:ok, uploaded} <- Upload.map_uploads(measured, &upload(&1, config)) do
              record.({uploaded, fn _ -> :ok end})
            end
          end)
        end,
        timeout: :infinity
      )
    end
  end

  defp with_upload_locks([], upload), do: upload.()

  defp with_upload_locks([sha256 | rest], upload) do
    Repo.query!("SELECT pg_advisory_lock_shared(hashtextextended($1, 0))", [sha256])

    try do
      with_upload_locks(rest, upload)
    after
      Repo.query!("SELECT pg_advisory_unlock_shared(hashtextextended($1, 0))", [sha256])
    end
  end

  defp upload(upload, config) do
    with :ok <- put(upload, config), do: {:ok, upload}
  end

  defp bounded_put(upload, config) do
    task = Task.async(fn -> put(upload, config) end)

    case Task.yield(task, @publish_timeout) || Task.shutdown(task, :brutal_kill) do
      {:ok, result} -> result
      _ -> {:error, :etimedout}
    end
  end

  defp put(%{path: path, metadata: metadata}, config) do
    options = [
      body: File.stream!(path, 65_536),
      headers: [{"content-length", to_string(metadata.size)}]
    ]

    case request(:put, "files/#{metadata.sha256}", config, options) do
      {:ok, %{status: status}} when status in 200..299 -> :ok
      _failure -> {:error, :eio}
    end
  end

  @impl true
  def get(sha256, acc, receive_chunk, config) do
    into = fn
      {:data, chunk}, {request, %{status: 200} = response} ->
        {action, acc} = receive_chunk.(chunk, Map.get(response.private, __MODULE__, acc))
        {action, {request, Req.Response.put_private(response, __MODULE__, acc)}}

      {:data, _chunk}, pair ->
        {:cont, pair}
    end

    case request(:get, "files/#{sha256}", config, into: into) do
      {:ok, %{status: 200, private: private}} -> {:ok, Map.get(private, __MODULE__, acc)}
      {:ok, %{status: 404}} -> {:error, :not_found}
      _failure -> {:error, :eio}
    end
  end

  @impl true
  def delete(sha256, config), do: delete_object("files/#{sha256}", config)

  def delete_object(key, config) do
    case request(:delete, key, config) do
      {:ok, %{status: status}} when status in 200..299 or status == 404 -> :ok
      _failure -> {:error, :eio}
    end
  end

  def list(directory, config), do: list(directory, config, nil, [])

  defp list(directory, config, continuation, listed) do
    query = [{"list-type", "2"}, {"prefix", directory <> "/"}]
    query = if continuation, do: [{"continuation-token", continuation} | query], else: query

    with {:ok, %{status: 200, body: body}} <- request(:get, "", config, params: query),
         {page, _rest} = :xmerl_scan.string(:erlang.binary_to_list(body), quiet: true),
         {:ok, objects} <- objects(page) do
      case text(page, "/ListBucketResult/NextContinuationToken") do
        "" -> {:ok, objects ++ listed}
        next -> list(directory, config, next, objects ++ listed)
      end
    else
      _failure -> {:error, :eio}
    end
  end

  defp objects(page) do
    ~c"/ListBucketResult/Contents"
    |> :xmerl_xpath.string(page)
    |> Enum.reduce_while({:ok, []}, fn contents, {:ok, objects} ->
      case DateTime.from_iso8601(text(contents, "LastModified")) do
        {:ok, last_modified, _offset} ->
          object = %{key: text(contents, "Key"), last_modified: last_modified}
          {:cont, {:ok, [object | objects]}}

        {:error, _reason} ->
          {:halt, :error}
      end
    end)
  end

  defp text(node, path) do
    {:xmlObj, :string, text} = :xmerl_xpath.string(~c"string(#{path})", node)
    List.to_string(text)
  end

  def signed_url(method, key, expires_in, config) do
    config
    |> Keyword.take([:region, :access_key_id, :secret_access_key])
    |> Keyword.merge(
      service: :s3,
      datetime: DateTime.utc_now(),
      method: method,
      url: url(key, config),
      expires: expires_in
    )
    |> Req.Utils.aws_sigv4_url()
    |> URI.to_string()
  end

  def url(key, config) do
    endpoint = String.trim_trailing(config[:endpoint], "/")
    URI.parse(String.trim_trailing("#{endpoint}/#{config[:bucket]}/#{key}", "/"))
  end

  defp request(method, key, config, options \\ []) do
    url = url(key, config)

    signature =
      config
      |> Keyword.take([:region, :access_key_id, :secret_access_key])
      |> Keyword.put(:service, :s3)

    Req.request(
      [
        method: method,
        url: url,
        headers: [{"host", url.authority}],
        aws_sigv4: signature,
        compressed: false,
        decode_body: false,
        redirect: false,
        retry: false
      ],
      options
    )
  end
end
