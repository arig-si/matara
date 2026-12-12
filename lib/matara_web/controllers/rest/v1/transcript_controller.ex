defmodule MataraWeb.Rest.V1.TranscriptController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Schemas, only: [counter: 1]

  alias Matara.Runtime
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas
  alias OpenApiSpex.Operation
  alias OpenApiSpex.Schema

  plug :require_json_object when action != :browser_show

  def create(conn, scope, %{id: id}),
    do: respond(conn, Runtime.append_transcript(scope, id, conn.body_params))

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

  def open_api_operation(:create) do
    fields = %{
      turn: %{counter(0) | maximum: 2_147_483_647},
      attempt: %Schema{
        type: :integer,
        description: "Defaults to the current attempt when out of range"
      },
      jsonl: %Schema{
        type: :string,
        minLength: 1,
        maxLength: 1_048_576,
        description: "Transcript bytes as a string, at most 1,048,576 bytes"
      },
      file: %Schema{type: :string, format: :uuid, description: "Dedupe file ID, paired with from"},
      from: Schemas.integer(0)
    }

    receipt =
      Schemas.object(%{
        id: Schemas.nullable(Schemas.id()),
        seq: Schemas.integer(0),
        work_item_id: Schemas.id(),
        attempt: counter(1),
        turn: counter(0),
        size: counter(0),
        created_at: Schemas.timestamp()
      })

    body = Operations.request_body(Schemas.object(fields, [:turn, :jsonl]), "Transcript part")

    Operations.build(
      :append_transcript,
      Operations.path_parameters([:id]),
      Schemas.data_schema(receipt),
      200,
      body
    )
  end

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

    parameters = Operations.path_parameters([:id]) ++ [attempt]
    operation = Operations.build_operation(:read_transcript, parameters, 200, response)
    %{operation | responses: Map.delete(operation.responses, 406)}
  end

  def open_api_operation(:browser_show), do: nil
end
