defmodule MataraWeb.Rest.V1.RunController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Schemas, only: [counter: 1, enum: 1, object: 1, object: 2]

  alias Matara.Runtime
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas
  alias OpenApiSpex.Schema

  plug :require_json_object

  def index(conn, scope, %{id: id} = params),
    do: respond(conn, Runtime.list_runs(scope, id, page_params(params)))

  def heartbeat(conn, scope, %{id: id}),
    do: respond(conn, Runtime.report_heartbeats(scope, id, conn.body_params))

  def report_state(conn, scope, %{id: id}) do
    with {:ok, current_run} <- Runtime.report_state(scope, id, conn.body_params),
         do: render(conn, :state, current_run: current_run)
  end

  def open_api_operation(:index) do
    :list_runs
    |> Operations.page("Run", [:id])
    |> Map.put(
      :description,
      "Runtime only. Includes items until their desired state and state are both stopped."
    )
  end

  def open_api_operation(:heartbeat) do
    runner =
      object(
        %{work_item_id: Schemas.id(), run: %{counter(0) | maximum: 2_147_483_647}},
        [:work_item_id]
      )

    runners = %{
      Schemas.array(runner)
      | maxItems: 10_000,
        description: "Runner heartbeats reported by the runtime."
    }

    body = Operations.request_body(object(%{runners: runners}))
    response = Schemas.data_schema(object(%{}))
    Operations.build(:report_heartbeat, Operations.path_parameters([:id]), response, 200, body)
  end

  def open_api_operation(:report_state) do
    fields = %{
      reason: Schemas.nullable(Schemas.text(2_000)),
      crashes: counter(0),
      run: counter(0)
    }

    waiting =
      Map.merge(fields, %{value: enum(["waiting"]), waiting_for: Schemas.required_text(200)})

    values = Schemas.run_state_value().enum -- ~w(waiting image_incompatible)
    other = Map.put(fields, :value, enum(values))

    image_incompatible =
      object(%{
        value: enum(["image_incompatible"]),
        run: counter(1),
        reason: %{
          Schemas.required_text(2_000)
          | pattern: "\\S",
            description:
              "Nonblank human-readable rejection reason. Matara trims leading and trailing whitespace."
        }
      })

    schema = %Schema{
      type: :object,
      oneOf: [
        object(waiting, [:value, :waiting_for]),
        object(other, [:value]),
        image_incompatible
      ]
    }

    Operations.write(:report_run_state, "Runner", [:id], schema,
      description:
        "Runtime only. An image rejection below the run of the stored state or desired state " <>
          "conflicts. A new rejection requires the desired state running and immediately holds " <>
          "the Work Item."
    )
  end
end
