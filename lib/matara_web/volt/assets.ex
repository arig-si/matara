defmodule MataraWeb.Volt.Assets do
  @moduledoc """
  The URLs of the browser bundle: the dev server's in development, otherwise the
  built files read from Volt's manifest.
  """

  alias MataraWeb.Volt.DevServer

  def client, do: if(dev_server?(), do: DevServer.client_path())

  def script do
    if dev_server?(),
      do: DevServer.script_path(),
      else: url(manifest()["app.js"]["file"])
  end

  def stylesheets do
    if dev_server?(), do: [DevServer.stylesheet_path()], else: built_stylesheets()
  end

  defp dev_server?, do: Application.get_env(:matara, :volt_dev_server, false)

  defp built_stylesheets do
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
