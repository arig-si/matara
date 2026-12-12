defmodule MataraWeb.RuntimeApi.V1.RunController do
  use MataraWeb.Rest.Controller, scope: false

  import MataraWeb.Rest.Schemas, only: [counter: 1, enum: 1, object: 1, object: 2]

  alias Matara.Work
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas
  alias MataraWeb.WorkJson
  alias OpenApiSpex.Schema

  plug :require_json_object

  def index(conn, %{id: id} = params), do: respond(conn, Work.list_runs(id, page_params(params)))

  def mint_token(conn, %{id: id}),
    do: respond(conn, Work.mint_runner_token(id, conn.body_params), :created)

  def report_actual(conn, %{id: id}) do
    with {:ok, runner} <- Work.report_actual(id, conn.body_params),
         do: respond(conn, {:ok, WorkJson.runner(runner)})
  end

  def open_api_operation(:index) do
    :list_runs
    |> Operations.page("Run", [:id])
    |> Map.put(:description, "Includes items until Wanted and Actual are both stopped.")
  end

  def open_api_operation(:mint_token) do
    schema = object(%{run: Schemas.integer(1)}, [:run])

    Operations.write(:mint_runner_token, "IssuedToken", [:id], schema,
      status: 201,
      description:
        "Send the launch generation assigned as MATARA_RUN. " <>
          "The token is bound to the Work Item and its Extension caller generation. " <>
          "Finished items return 409."
    )
  end

  def open_api_operation(:report_actual) do
    fields = %{
      reason: Schemas.nullable(Schemas.text(2_000)),
      crashes: counter(0),
      run: counter(0)
    }

    waiting =
      Map.merge(fields, %{value: enum(["waiting"]), waiting_for: Schemas.required_text(200)})

    values = Schemas.actual_value().enum -- ~w(waiting image_incompatible)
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

    Operations.write(:report_actual, "Runner", [:id], schema,
      description:
        "An image rejection below the stored Actual or Wanted generation conflicts. " <>
          "A new rejection requires Wanted running and immediately holds the Work Item."
    )
  end
end
