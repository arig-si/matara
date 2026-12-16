defmodule MataraWeb.Rest.V1.TranscriptController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Schemas, only: [counter: 1]

  alias Matara.Runtime
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas
  alias OpenApiSpex.Operation

  def show(conn, scope, %{id: id} = params) do
    with {:ok, body} <- Runtime.read_transcript(scope, id, params["attempt"]) do
      conn
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_content_type("text/plain")
      |> send_resp(200, body)
    end
  end

  def browser_show(conn, scope, params), do: show(conn, scope, params)

  def open_api_operation(:show) do
    attempt =
      Operation.parameter(
        :attempt,
        :query,
        %{counter(1) | maximum: 2_147_483_647},
        "Return only this attempt without marker lines"
      )

    response =
      Operation.response(
        "Transcript bytes in attempt and sequence order",
        "text/plain",
        Schemas.text()
      )

    parameters = Operations.path_parameters(id: Schemas.work_item_id()) ++ [attempt]
    operation = Operations.build_operation(:read_transcript, parameters, 200, response)
    %{operation | responses: Map.delete(operation.responses, 406)}
  end

  def open_api_operation(:browser_show), do: nil
end
