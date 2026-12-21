defmodule MataraWeb.Work.TranscriptController do
  use MataraWeb, :controller

  alias Matara.Runtime

  action_fallback MataraWeb.Rest.V1.FallbackController

  def show(conn, %{"id" => id} = params) do
    with {:ok, body} <- Runtime.read_transcript(conn.assigns.current_scope, id, params["attempt"]) do
      conn
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_content_type("text/plain")
      |> send_resp(200, body)
    end
  end
end
