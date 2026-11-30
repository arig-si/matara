defmodule MataraWeb.Rest.WakeOperations do
  @moduledoc false

  import MataraWeb.Rest.Schemas, only: [id: 0, ref: 1]
  alias OpenApiSpex.{Operation, Schema}

  def operation(:wake) do
    %Operation{
      operationId: "wake",
      summary: "Stream Work Item wakes",
      description: """
      Requires the runner bearer for this item. Each connection starts with a state
      snapshot followed by `approval_changed`, which carries `{"revision":n}`.
      The revision is the latest answer or closure History sequence for the item,
      or zero, and later increases produce another hint. Each SSE event has one
      JSON data line. State changes carry `{"state":"<state>"}`. The `inbox` event
      carries `{"pending":n}` when the count changes to a positive integer, including on
      connection. `accepted` and `cancelled` carry their state and end the stream.
      A keep-alive comment is sent after five seconds without a History notification.
      """,
      parameters: [Operation.parameter(:id, :path, id(), "Work Item ID", required: true)],
      responses: %{
        200 =>
          Operation.response("Wake stream", "text/event-stream", %Schema{
            type: :string,
            example:
              "event: state\ndata: {\"state\":\"in_work\"}\n\nevent: approval_changed\ndata: {\"revision\":0}\n\nevent: inbox\ndata: {\"pending\":1}\n\n"
          }),
        401 => Operation.response("Authentication required", "application/json", ref("Error")),
        403 => Operation.response("Runner token required", "application/json", ref("Error")),
        404 => Operation.response("Item not found", "application/json", ref("Error"))
      }
    }
  end
end
