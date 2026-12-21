defmodule MataraWeb.RuntimeApi.V1.RunnerController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Operations, only: [write: 4]

  import MataraWeb.Rest.Schemas,
    only: [counter: 1, enum: 1, nullable: 1, object: 1, object: 2, text: 1]

  import MataraWeb.Rest.ViewHelpers, only: [as_data: 2]

  alias Matara.OpenApiSchema.CurrentRunResponse
  alias Matara.OpenApiSchema.FloorResponse
  alias Matara.OpenApiSchema.HandoffDestinationResponse
  alias Matara.OpenApiSchema.RevisionResponse
  alias Matara.OpenApiSchema.RuntimeStationResponse
  alias Matara.OpenApiSchema.StationSetupResponse
  alias Matara.OpenApiSchema.WorkItemDetailResponse
  alias Matara.Runtime
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas
  alias OpenApiSpex.Response
  alias OpenApiSpex.Schema

  plug :require_json_object when action != :report_session

  def work_item(conn, scope, _params),
    do:
      respond(
        conn,
        Runtime.fetch_runner_work_item(scope, scope.subject_id),
        :ok,
        WorkItemDetailResponse
      )

  def station(conn, scope, _params),
    do:
      respond(
        conn,
        Runtime.fetch_runner_station(scope, scope.subject_id),
        :ok,
        RuntimeStationResponse
      )

  def stations(conn, scope, _params),
    do:
      respond(
        conn,
        Runtime.list_runner_handoff_destinations(scope, scope.subject_id),
        :ok,
        Schemas.array(HandoffDestinationResponse)
      )

  def revision(conn, scope, _params),
    do:
      respond(conn, Runtime.fetch_runner_revision(scope, scope.subject_id), :ok, RevisionResponse)

  def floor(conn, scope, _params),
    do: respond(conn, Runtime.fetch_runner_floor(scope, scope.subject_id), :ok, FloorResponse)

  def setup(conn, scope, _params),
    do:
      respond(
        conn,
        Runtime.fetch_runner_setup(scope, scope.subject_id),
        :ok,
        StationSetupResponse
      )

  def heartbeat(conn, scope, _params) do
    with {:ok, current_run} <-
           Runtime.report_heartbeat(scope, scope.subject_id, conn.body_params),
         do: json(conn, as_data(current_run, CurrentRunResponse))
  end

  def park(conn, scope, _params) do
    with {:ok, _current_run} <- Runtime.park_runner(scope, scope.subject_id),
         do: send_resp(conn, 204, "")
  end

  def report_session(conn, scope, _params) do
    with_private_body(conn, fn conn, attrs ->
      with {:ok, current_run} <- Runtime.report_session(scope, scope.subject_id, attrs),
           do: json(conn, as_data(current_run, CurrentRunResponse))
    end)
  end

  def open_api_operation(:work_item), do: Operations.read(:runner_work_item, "WorkItemDetail", [])

  def open_api_operation(:station), do: Operations.read(:runner_station, "RuntimeStation", [])

  def open_api_operation(:stations) do
    schema = Schemas.data_schema(Schemas.array(Schemas.ref("HandoffDestination")))

    :list_runner_handoff_destinations
    |> Operations.build([], schema, 200, nil)
    |> Map.put(:description, "The Stations the Runner's Station can hand off to.")
  end

  def open_api_operation(:revision), do: Operations.read(:runner_revision, "Revision", [])
  def open_api_operation(:floor), do: Operations.read(:runner_floor, "Floor", [])

  def open_api_operation(:setup), do: Operations.read(:runner_setup, "StationSetup", [])

  def open_api_operation(:heartbeat),
    do: write(:runner_heartbeat, "CurrentRun", [], object(%{run: counter(0)}))

  def open_api_operation(:park) do
    response = %Response{description: "No Content"}
    Operations.build_operation(:park_runner, [], 204, response)
  end

  def open_api_operation(:report_session) do
    reason = nullable(text(2_000))
    retry = counter(1)
    retries = %{counter(1) | description: "Must be at least retry."}

    schema = %Schema{
      type: :object,
      oneOf: [
        session_body("working", %{turn: counter(1)}),
        session_body("idle", %{reason: reason}),
        session_body(
          "waiting",
          %{
            waiting_for: %{Schemas.required_text(200) | not: enum(["approval"])},
            until: Schemas.timestamp(),
            reason: reason,
            turn: counter(1)
          },
          [:waiting_for]
        ),
        session_body(
          "waiting",
          %{waiting_for: enum(["approval"]), turn: counter(1)},
          [:waiting_for, :turn]
        ),
        session_body(
          "retrying",
          %{
            until: Schemas.timestamp(),
            retry: retry,
            retries: retries,
            reason: reason,
            turn: counter(1)
          },
          [:until, :retry, :retries]
        ),
        session_body(
          "gave_up",
          %{
            reason: Schemas.required_text(2_000),
            turn: counter(1),
            setup_output: %{
              text(2_000)
              | description: "Private output tail for Work Order viewers."
            }
          },
          [:reason]
        )
      ]
    }

    write(:report_session, "CurrentRun", [], schema)
  end

  defp session_body(status, fields, required \\ []) do
    fields = Map.merge(fields, %{status: enum([status]), run: counter(0)})
    object(fields, [:status, :run | required])
  end
end
