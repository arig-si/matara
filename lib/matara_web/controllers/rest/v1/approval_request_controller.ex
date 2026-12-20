defmodule MataraWeb.Rest.V1.ApprovalRequestController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Operations, only: [write: 5]
  import MataraWeb.Rest.Schemas, only: [object: 1]

  alias Matara.OpenApiSchema.ApprovalRequestResponse
  alias Matara.Runtime
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas
  alias OpenApiSpex.Operation

  plug :require_json_object

  def index(conn, scope, _params) do
    with {:ok, page} <- Runtime.list_approval_requests(scope, conn.query_params),
         do: json(conn, as_page(page, ApprovalRequestResponse))
  end

  def show(conn, scope, %{id: id}),
    do: json(conn, as_data(Runtime.get_approval_request!(scope, id), ApprovalRequestResponse))

  def answer(conn, scope, %{id: id}) do
    with {:ok, _answered} <- Runtime.answer_approval_request(scope, id, conn.body_params),
         do: show(conn, scope, %{id: id})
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
      object(%{action: ApprovalRequestResponse.schema().properties.offered_actions.items}),
      description:
        "User bearer. Choose one of the offered actions. Repeated or stale answers conflict."
    )
  end
end
