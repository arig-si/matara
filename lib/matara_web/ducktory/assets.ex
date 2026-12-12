defmodule MataraWeb.Ducktory.Assets do
  @moduledoc """
  The URLs of the built Ducktory bundle, read from Volt's manifest.
  """

  def script, do: url(manifest()["app.js"]["file"])

  def stylesheets do
    manifest = manifest()

    [manifest["tailwind.css"]["file"] | List.wrap(manifest["app.js"]["css"])]
    |> Enum.reject(&is_nil/1)
    |> Enum.map(&url/1)
  end

  defp url(nil), do: nil
  defp url(file), do: MataraWeb.Endpoint.static_path("/assets/ducktory/" <> file)

  defp manifest do
    case File.read(Application.app_dir(:matara, "priv/static/assets/ducktory/manifest.json")) do
      {:ok, json} -> Jason.decode!(json)
      {:error, _} -> %{}
    end
  end
end
