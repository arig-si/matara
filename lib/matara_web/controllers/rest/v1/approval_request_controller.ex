defmodule MataraWeb.Rest.V1.ApprovalRequestController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Operations, only: [write: 5]
  import MataraWeb.Rest.Schemas, only: [object: 1]

  alias Matara.Runtime
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas
  alias OpenApiSpex.Operation

  plug :require_json_object

  def index(conn, scope, _params),
    do: respond(conn, Runtime.list_approval_requests(scope, conn.query_params))

  def show(conn, scope, %{id: id}),
    do: respond(conn, {:ok, Runtime.get_approval_request!(scope, id)})

  def answer(conn, scope, %{id: id}) do
    with {:ok, _answered} <- Runtime.answer_approval_request(scope, id, conn.body_params),
         do: respond(conn, {:ok, Runtime.get_approval_request!(scope, id)})
  end

  def open_api_operation(:index) do
    filter = Operation.parameter(:work_order_id, :query, Schemas.id(), "Filter by Work Order")

    %{
      Operations.page(:list_approval_requests, "ApprovalRequest", [], [filter])
      | description:
          "User bearer. Lists waiting requests in ascending ID order. " <>
            "An order outside your approval scope has an empty list."
    }
  end

  def open_api_operation(:show) do
    %{
      Operations.read(:get_approval_request, "ApprovalRequest", [:id])
      | description: "User bearer. Available in any state to the order's approval authority."
    }
  end

  def open_api_operation(:answer) do
    write(
      :answer_approval_request,
      "ApprovalRequest",
      [:id],
      object(%{action: Schemas.approval_action()}),
      description:
        "User bearer. Choose one of the offered actions. Repeated or stale answers conflict."
    )
  end
end
