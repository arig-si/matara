defmodule Matara.Files.Storage.Disk do
  @moduledoc false
  @behaviour Matara.Files.Storage

  alias Matara.Files.Storage

  @impl true
  def with_uploads(floor_id, uploads, _config, record) do
    staging = Path.join(Storage.root(), "staging")
    dir = Path.join(staging, random_name())
    File.mkdir_p!(staging)
    File.mkdir!(dir)

    try do
      with {:ok, staged} <- Storage.map_uploads(uploads, &stage(&1, dir)) do
        # Only the final link needs the caller's Floor lock.
        record.({staged, &publish(&1.temporary, {floor_id, &1.metadata.sha256})})
      end
    after
      File.rm_rf(dir)
    end
  end

  defp stage(upload, dir) do
    temporary = Path.join(dir, random_name())

    File.open!(temporary, [:binary, :write, :exclusive], fn output ->
      with {:ok, measured} <- Storage.measure(upload, &IO.binwrite(output, &1)) do
        {:ok, Map.put(measured, :temporary, temporary)}
      end
    end)
  end

  defp random_name do
    Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)
  end

  defp publish(source, key) do
    target = path(key)

    with :ok <- File.mkdir_p(Path.dirname(target)) do
      # Publish the complete file atomically without replacing a concurrent upload.
      case File.ln(source, target) do
        {:error, :eexist} -> :ok
        result -> result
      end
    end
  end

  @impl true
  def get(key, acc, receive_chunk, _config) do
    source = path(key)

    if File.regular?(source) do
      {:ok, source |> File.stream!(65_536) |> Enum.reduce_while(acc, receive_chunk)}
    else
      {:error, :not_found}
    end
  end

  @impl true
  def delete(floor_id, _digests, _config) do
    case File.rm_rf(floor_dir(floor_id)) do
      {:ok, _paths} -> :ok
      {:error, reason, _path} -> {:error, reason}
    end
  end

  defp path({floor_id, sha256}), do: Path.join(floor_dir(floor_id), sha256)
  defp floor_dir(floor_id), do: Path.join(Storage.root(), floor_id)
end
