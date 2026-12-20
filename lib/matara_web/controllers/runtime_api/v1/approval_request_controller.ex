defmodule MataraWeb.RuntimeApi.V1.ApprovalRequestController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Operations, only: [write: 5]
  import MataraWeb.Rest.Schemas, only: [object: 1]

  alias Matara.OpenApiSchema.RunnerApprovalRequestResponse
  alias Matara.Runtime
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas
  alias OpenApiSpex.Operation
  alias OpenApiSpex.Response

  plug :require_json_object

  def create(conn, scope, _params) do
    with {:ok, outcome, record} <-
           Runtime.raise_approval_request(scope, scope.subject_id, conn.body_params) do
      status = if(outcome == :created, do: :created, else: :ok)
      conn |> put_status(status) |> render_request({:ok, record})
    end
  end

  def show(conn, scope, %{id: id}) do
    item_id = scope.subject_id

    render_request(
      conn,
      Runtime.fetch_runner_approval_request(scope, item_id, id, conn.query_params)
    )
  end

  def close(conn, scope, %{id: id}) do
    item_id = scope.subject_id
    render_request(conn, Runtime.close_approval_request(scope, item_id, id, conn.body_params))
  end

  defp render_request(conn, {:ok, request}),
    do: json(conn, as_data(request, RunnerApprovalRequestResponse))

  defp render_request(_conn, error), do: error

  def record_diagnostic(conn, scope, %{request_id: request_id}) do
    item_id = scope.subject_id
    attrs = Map.put(conn.body_params, "request_id", request_id)

    with :ok <- Runtime.record_untranslatable_permission(scope, item_id, attrs) do
      send_resp(conn, :no_content, "")
    end
  end

  def open_api_operation(:create) do
    actions = %{
      raised().offered_actions
      | minItems: 2,
        not: Schemas.array(Schemas.enum(~w(allow_once allow_for_work_item))),
        description: "Must contain reject and at least one supported allow."
    }

    schema = raised() |> Map.put(:offered_actions, actions) |> object()

    operation =
      write(:raise_approval_request, "RunnerApprovalRequest", [], schema,
        status: 201,
        description:
          "Runner token. Send the current Run. Use a stable request ID per callback. " <>
            "An identical retry returns the original record."
      )

    receipt =
      Operations.json_response(
        "Identical retry",
        Schemas.data_schema(Schemas.ref("RunnerApprovalRequest"))
      )

    %{operation | responses: Map.put(operation.responses, 200, receipt)}
  end

  def open_api_operation(:show) do
    run =
      Operation.parameter(:run, :query, run_schema(), "Run of the Runner", required: true)

    parameters = Operations.path_parameters([:id]) ++ [run]

    %{
      Operations.build(
        :get_runner_approval_request,
        parameters,
        Schemas.data_schema(Schemas.ref("RunnerApprovalRequest")),
        200,
        nil
      )
      | description:
          "Runner token. Send the current Run. Reads a request of that Run before " <>
            "delivering a callback decision."
    }
  end

  def open_api_operation(:close) do
    write(
      :close_approval_request,
      "RunnerApprovalRequest",
      [:id],
      object(%{run: run_schema()}),
      description:
        "Runner token. Send the current Run. Withdraws a lost callback of that Run " <>
          "and preserves any recorded answer."
    )
  end

  def open_api_operation(:record_diagnostic) do
    body =
      raised()
      |> Map.take([:run, :tool_name])
      |> object()
      |> Operations.request_body()

    %{
      Operations.build_operation(
        :record_approval_diagnostic,
        Operations.path_parameters([:request_id]),
        204,
        %Response{description: "Diagnostic recorded or identical retry"},
        body,
        %{409 => "The run is not the Run the Runtime recorded, or the Work Item ended"}
      )
      | description:
          "Runner token. Send the current Run. Record an untranslatable permission " <>
            "in Work Item history. " <>
            "Use a stable request UUID per callback."
    }
  end

  defp raised do
    Map.take(
      RunnerApprovalRequestResponse.schema().properties,
      ~w(request_id run tool_name title arguments reason offered_actions)a
    )
  end

  defp run_schema, do: raised().run
end
