defmodule MataraWeb.RuntimeApi.V1.RunController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Schemas, only: [counter: 1, enum: 1, object: 1, object: 2]
  import MataraWeb.Rest.ViewHelpers, only: [as_data: 2]

  alias Matara.OpenApiSchema.CurrentRunResponse
  alias Matara.OpenApiSchema.RunResponse
  alias Matara.Runtime
  alias Matara.Work
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas
  alias OpenApiSpex.Schema

  plug :require_json_object

  def index(conn, scope, %{id: id} = params),
    do: respond(conn, Runtime.list_runs(scope, id, page_params(params)), :ok, RunResponse)

  def mint_token(conn, scope, %{id: id}) do
    with {:ok, work_order, version} <- Work.assign_worker(scope, id, "runner:#{id}"),
         :ok <- Work.await_attachments(work_order.id, version),
         :ok <- Work.await_work_items(work_order.id, version),
         {:ok, token} <- Runtime.mint_runner_token(scope, id, conn.body_params) do
      respond(conn, {:ok, token}, :created)
    end
  end

  def report_state(conn, scope, %{id: id}) do
    with {:ok, current_run} <- Runtime.report_state(scope, id, conn.body_params),
         do: json(conn, as_data(current_run, CurrentRunResponse))
  end

  def open_api_operation(:index) do
    :list_runs
    |> Operations.page("Run", id: Schemas.floor_id())
    |> Map.put(
      :description,
      "Includes items until their desired state and state are both stopped."
    )
  end

  def open_api_operation(:mint_token) do
    schema = object(%{run: Schemas.integer(1)}, [:run])

    Operations.write(:mint_runner_token, "IssuedToken", [id: Schemas.work_item_id()], schema,
      status: 201,
      description:
        "Send the launch generation assigned as MATARA_RUN. " <>
          "Earlier tokens for this Runner are revoked in the background. " <>
          "A generation below the Runtime's current one, or a finished item, returns 409."
    )
  end

  def open_api_operation(:report_state) do
    fields = %{
      reason: Schemas.nullable(Schemas.text(2_000)),
      crashes: counter(0),
      run: counter(0)
    }

    waiting =
      Map.merge(fields, %{value: enum(["waiting"]), waiting_for: Schemas.required_text(200)})

    values =
      CurrentRunResponse.schema().properties.state.properties.value.enum --
        ~w(waiting image_incompatible)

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

    Operations.write(:report_run_state, "CurrentRun", [id: Schemas.work_item_id()], schema,
      description:
        "An image rejection below the run of the stored state or desired state conflicts. " <>
          "A new rejection requires the desired state running and immediately holds the Work Item."
    )
  end
end
