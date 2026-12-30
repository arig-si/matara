defmodule MataraWeb.ReturnFiles do
  @moduledoc false

  import Plug.Conn

  alias Matara.Floors

  @markdown_limit 256 * 1024
  @image_limit 10 * 1024 * 1024
  @images %{
    ".png" => "image/png",
    ".jpg" => "image/jpeg",
    ".jpeg" => "image/jpeg",
    ".gif" => "image/gif",
    ".webp" => "image/webp"
  }

  def private_response(conn) do
    conn
    |> put_resp_header("cache-control", "private, no-store")
    |> put_resp_header("x-content-type-options", "nosniff")
  end

  def parse_position(attempt, position) do
    with {a, ""} when a in 1..2_147_483_647 <- Integer.parse(attempt),
         {p, ""} when p in 0..99 <- Integer.parse(position) do
      {:ok, a, p}
    else
      _ -> {:error, :not_found}
    end
  end

  def props(order_id, file) do
    base = "/orders/#{order_id}/returns/#{file.attempt}/#{file.position}"

    preview =
      case candidate(file.label, file.size) do
        :markdown -> %{kind: "markdown", url: base <> "/preview"}
        {:image, _} -> %{kind: "image", url: base <> "/preview"}
        nil -> nil
      end

    %{label: file.label, downloadUrl: base <> "/download", preview: preview}
  end

  def preview(label, file) do
    case candidate(label, file.size) do
      :markdown -> read(file, @markdown_limit, &markdown/1)
      {:image, mime} -> read(file, @image_limit, &image(&1, mime))
      nil -> {:error, :unsupported}
    end
  end

  defp candidate(label, size) do
    ext = label |> Path.extname() |> String.downcase()

    cond do
      ext in [".md", ".markdown"] and size <= @markdown_limit -> :markdown
      is_map_key(@images, ext) and size <= @image_limit -> {:image, @images[ext]}
      true -> nil
    end
  end

  defp read(file, limit, validate) do
    with {:ok, {chunks, size}} <- Floors.stream_file(file, {[], 0}, &collect(&1, &2, limit)),
         true <- size == file.size do
      chunks |> Enum.reverse() |> IO.iodata_to_binary() |> validate.()
    else
      {:error, :not_found} = error -> error
      _ -> {:error, :unsupported}
    end
  end

  defp collect(chunk, {chunks, size}, limit) do
    size = size + byte_size(chunk)
    if size <= limit, do: {:cont, {[chunk | chunks], size}}, else: {:halt, {[], -1}}
  end

  defp markdown(bytes) do
    if String.valid?(bytes) and :binary.match(bytes, <<0>>) == :nomatch,
      do: {:markdown, MataraWeb.Markdown.to_preview_html(bytes)},
      else: {:error, :unsupported}
  end

  defp image(bytes, mime) do
    if signature?(bytes, mime), do: {:image, mime, bytes}, else: {:error, :unsupported}
  end

  defp signature?(<<137, "PNG\r\n", 26, 10, _::binary>>, "image/png"), do: true
  defp signature?(<<255, 216, 255, _::binary>>, "image/jpeg"), do: true

  defp signature?(<<version::binary-size(6), _::binary>>, "image/gif")
       when version in ["GIF87a", "GIF89a"], do: true

  defp signature?(<<"RIFF", _size::little-32, "WEBP", _::binary>>, "image/webp"), do: true
  defp signature?(_bytes, _mime), do: false
end
