defmodule Matara.Files.Upload do
  @moduledoc false

  @max_size 104_857_600
  @default_media_type "application/octet-stream"

  def max_size, do: @max_size

  def size_error, do: upload_error("must be at most #{@max_size} bytes")
  def upload_error(message), do: {:error, Ecto.Changeset.add_error(change(), :file, message)}

  def map_uploads(uploads, operation) do
    uploads
    |> Enum.reduce_while({:ok, []}, fn upload, {:ok, completed} ->
      try do
        case operation.(upload) do
          {:ok, value} -> {:cont, {:ok, [value | completed]}}
          {:error, reason} -> upload_failure(upload, reason)
        end
      rescue
        error in File.Error -> upload_failure(upload, error.reason)
      end
    end)
    |> case do
      {:ok, completed} -> {:ok, Enum.reverse(completed)}
      error -> error
    end
  end

  def media_type(type) when is_binary(type) do
    with true <- Regex.match?(~r/\A[\x20-\x7E]+\z/, type),
         {:ok, _, _, _} <- Plug.Conn.Utils.content_type(type) do
      type
    else
      _ -> @default_media_type
    end
  end

  def media_type(_type), do: @default_media_type

  defp upload_failure(upload, reason) do
    error = %File.Error{action: "publish File", path: upload.path, reason: reason}
    {:halt, {:error, {:upload, upload, error}}}
  end

  defp change, do: Ecto.Changeset.change({%{}, %{file: :string}})
end
