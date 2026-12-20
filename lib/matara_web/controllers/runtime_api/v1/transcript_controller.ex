defmodule MataraWeb.RuntimeApi.V1.TranscriptController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Schemas, only: [counter: 1]

  alias Matara.Runtime
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas
  alias OpenApiSpex.Schema

  plug :require_json_object

  def create(conn, scope, _params),
    do: respond(conn, Runtime.append_transcript(scope, scope.subject_id, conn.body_params))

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
        work_item_id: Schemas.work_item_id(),
        attempt: counter(1),
        turn: counter(0),
        size: counter(0),
        created_at: Schemas.timestamp()
      })

    body = Operations.request_body(Schemas.object(fields, [:turn, :jsonl]), "Transcript part")

    Operations.build(
      :append_transcript,
      [],
      Schemas.data_schema(receipt),
      200,
      body
    )
  end
end
