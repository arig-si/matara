defmodule MataraWeb.Rest.V1.ApprovalRequestController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Operations, only: [write: 5]
  import MataraWeb.Rest.Schemas, only: [object: 1]

  alias Matara.Runtime
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas
  alias OpenApiSpex.Operation
  alias OpenApiSpex.Response

  plug :require_json_object

  def index(conn, scope, _params),
    do: respond(conn, Runtime.list_approval_requests(scope, conn.query_params))

  def show(conn, scope, %{id: id}),
    do: respond(conn, {:ok, Runtime.get_approval_request!(scope, id)})

  def answer(conn, scope, %{id: id}),
    do: respond(conn, Runtime.answer_approval_request(scope, id, conn.body_params))

  def create(conn, scope, %{item_id: item_id}) do
    case Runtime.raise_approval_request(scope, item_id, conn.body_params) do
      {:ok, :created, record} -> respond(conn, {:ok, record}, :created)
      {:ok, :existing, record} -> respond(conn, {:ok, record})
      {:error, _} = error -> error
    end
  end

  def runner_show(conn, scope, %{item_id: item_id, id: id}),
    do: respond(conn, Runtime.get_runner_approval_request(scope, item_id, id, conn.query_params))

  def close(conn, scope, %{item_id: item_id, id: id}),
    do: respond(conn, Runtime.close_approval_request(scope, item_id, id, conn.body_params))

  def record_diagnostic(conn, scope, %{item_id: item_id, request_id: request_id}) do
    attrs = Map.put(conn.body_params, "request_id", request_id)

    with :ok <- Runtime.record_untranslatable_permission(scope, item_id, attrs) do
      send_resp(conn, :no_content, "")
    end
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

  def open_api_operation(:create) do
    actions = %{
      Schemas.approval_actions()
      | minItems: 2,
        not: Schemas.array(Schemas.enum(~w(allow_once allow_for_work_item))),
        description: "Must contain reject and at least one supported allow."
    }

    schema =
      Schemas.approval_payload()
      |> Map.put(:request_id, Schemas.id())
      |> Map.put(:run, run_schema())
      |> Map.put(:offered_actions, actions)
      |> object()

    operation =
      write(:raise_approval_request, "ApprovalRequest", [:item_id], schema,
        status: 201,
        description:
          "Item bearer. Send the current Run. Use a stable request ID per callback. " <>
            "An identical retry returns the original record."
      )

    receipt =
      Operations.json_response(
        "Identical retry",
        Schemas.data_schema(Schemas.ref("ApprovalRequest"))
      )

    %{operation | responses: Map.put(operation.responses, 200, receipt)}
  end

  def open_api_operation(:runner_show) do
    run =
      Operation.parameter(:run, :query, run_schema(), "Run of the Runner", required: true)

    parameters = Operations.path_parameters([:item_id, :id]) ++ [run]

    %{
      Operations.build(
        :get_runner_approval_request,
        parameters,
        Schemas.data_schema(Schemas.ref("ApprovalRequest")),
        200,
        nil
      )
      | description:
          "Item bearer. Send the current Run. Reads a request of that Run before " <>
            "delivering a callback decision."
    }
  end

  def open_api_operation(:close) do
    write(
      :close_approval_request,
      "ApprovalRequest",
      [:item_id, :id],
      object(%{run: run_schema()}),
      description:
        "Item bearer. Send the current Run. Withdraws a lost callback of that Run " <>
          "and preserves any recorded answer."
    )
  end

  def open_api_operation(:record_diagnostic) do
    body =
      Operations.request_body(
        object(%{run: run_schema(), tool_name: Schemas.approval_payload().tool_name})
      )

    %{
      Operations.build_operation(
        :record_approval_diagnostic,
        Operations.path_parameters([:item_id, :request_id]),
        204,
        %Response{description: "Diagnostic recorded or identical retry"},
        body,
        %{409 => "The run is not the Run the Runtime recorded, or the Work Item ended"}
      )
      | description:
          "Item bearer. Send the current Run. Record an untranslatable permission " <>
            "in Work Item history. " <>
            "Use a stable request UUID per callback."
    }
  end

  defp run_schema, do: Schemas.integer(0)
end
