defmodule Matara.Files.Storage.S3 do
  @moduledoc false
  @behaviour Matara.Files.Storage

  import Ecto.Query

  alias Matara.Files.File, as: StoredFile
  alias Matara.Files.Storage
  alias Matara.Repo

  @impl true
  def with_uploads(_floor_id, uploads, config, record) do
    with {:ok, measured} <- Storage.map_uploads(uploads, &Storage.measure/1) do
      digests = measured |> Enum.map(& &1.metadata.sha256) |> Enum.uniq() |> Enum.sort()

      # Keep deletion out until registration commits, without an open transaction during PUT.
      Repo.checkout(
        fn ->
          with_upload_locks(digests, fn ->
            with {:ok, uploaded} <- Storage.map_uploads(measured, &put(&1, config)) do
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

  defp put(%{path: path, metadata: metadata} = upload, config) do
    options = [
      body: File.stream!(path, 65_536),
      headers: [{"content-length", to_string(metadata.size)}]
    ]

    case request(:put, metadata.sha256, config, options) do
      {:ok, %{status: status}} when status in 200..299 -> {:ok, upload}
      _failure -> {:error, :eio}
    end
  end

  @impl true
  def get({_floor_id, sha256}, acc, receive_chunk, config) do
    into = fn
      {:data, chunk}, {request, %{status: 200} = response} ->
        {action, acc} = receive_chunk.(chunk, Map.get(response.private, __MODULE__, acc))
        {action, {request, Req.Response.put_private(response, __MODULE__, acc)}}

      {:data, _chunk}, pair ->
        {:cont, pair}
    end

    case request(:get, sha256, config, into: into) do
      {:ok, %{status: 200, private: private}} -> {:ok, Map.get(private, __MODULE__, acc)}
      {:ok, %{status: 404}} -> {:error, :not_found}
      _failure -> {:error, :eio}
    end
  end

  @impl true
  def delete(_floor_id, files, config) do
    files
    |> Enum.uniq_by(& &1.sha256)
    |> Enum.reduce_while(:ok, fn %StoredFile{sha256: sha256}, :ok ->
      case delete_if_unused(sha256, config) do
        {:ok, :ok} -> {:cont, :ok}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  defp delete_if_unused(sha256, config) do
    Repo.transact(fn ->
      Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [sha256])

      if Repo.exists?(from file in StoredFile, where: file.sha256 == ^sha256) do
        {:ok, :ok}
      else
        delete_object(sha256, config)
      end
    end)
  end

  defp delete_object(sha256, config) do
    case request(:delete, sha256, config) do
      {:ok, %{status: status}} when status in 200..299 or status == 404 -> {:ok, :ok}
      _failure -> {:error, :eio}
    end
  end

  defp request(method, sha256, config, options \\ []) do
    endpoint = String.trim_trailing(config[:endpoint], "/")
    url = URI.parse("#{endpoint}/#{config[:bucket]}/files/#{sha256}")

    signature =
      config
      |> Keyword.take([:region, :access_key_id, :secret_access_key])
      |> Keyword.put(:service, :s3)

    Req.new(
      method: method,
      url: url,
      headers: [{"host", url.authority}],
      aws_sigv4: signature,
      compressed: false,
      decode_body: false,
      redirect: false,
      retry: false
    )
    |> Req.request(options)
  end
end
