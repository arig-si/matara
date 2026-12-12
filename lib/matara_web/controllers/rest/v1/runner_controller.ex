defmodule MataraWeb.Rest.V1.RunnerController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Operations, only: [write: 4, write: 5]

  import MataraWeb.Rest.Schemas,
    only: [counter: 1, enum: 1, nullable: 1, object: 1, object: 2, text: 0, text: 1]

  alias Matara.Runtime
  alias Matara.Work
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas
  alias OpenApiSpex.Response
  alias OpenApiSpex.Schema

  plug :require_json_object when action != :report_session

  def show(conn, scope, %{id: id}) do
    with {:ok, view} <- Runtime.get_runner_bootstrap(scope, id) do
      conn
      |> put_resp_header("cache-control", "no-store")
      |> render(:show, view: view, id: id)
    end
  end

  def read_inbox(conn, scope, %{id: id}) do
    with {:ok, inbox} <- Work.read_inbox(scope, id), do: render(conn, :inbox, inbox: inbox)
  end

  def heartbeat(conn, scope, %{id: id}) do
    with {:ok, runner} <- Runtime.report_heartbeat(scope, id, conn.body_params),
         do: render(conn, :runner, runner: runner)
  end

  def park(conn, scope, %{id: id}) do
    with {:ok, _runner} <- Runtime.park_runner(scope, id), do: send_resp(conn, 204, "")
  end

  def report_session(conn, scope, %{id: id}) do
    with_private_body(conn, fn conn, attrs ->
      with {:ok, runner} <- Runtime.report_session(scope, id, attrs),
           do: render(conn, :runner, runner: runner)
    end)
  end

  def report_spend(conn, scope, %{id: id}) do
    with {:ok, _work_order} <- Work.report_spend(scope, id, conn.body_params) do
      item = Work.get_work_item!(scope, id)

      render(conn, :spend,
        item: item,
        run: Runtime.current_run(item.id),
        amount: conn.body_params["amount_nano"]
      )
    end
  end

  def mint_token(conn, scope, %{id: id}),
    do: respond(conn, Runtime.mint_runner_token(scope, id, conn.body_params), :created)

  def open_api_operation(:show), do: Operations.read(:agent_view, "AgentView", [:id])

  def open_api_operation(:read_inbox) do
    write(:read_inbox, "Inbox", [:id], nil,
      description: "Reads and marks up to 100 entries for the runner's Work Item, oldest first."
    )
  end

  def open_api_operation(:heartbeat),
    do: write(:runner_heartbeat, "Runner", [:id], object(%{run: counter(0)}))

  def open_api_operation(:park) do
    response = %Response{description: "No Content"}
    Operations.build_operation(:park_runner, Operations.path_parameters([:id]), 204, response)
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

    write(:report_session, "Runner", [:id], schema)
  end

  def open_api_operation(:report_spend) do
    count = %{
      nullable(%Schema{type: :integer})
      | description:
          "Nonnegative counts above the signed 64-bit maximum are clamped. Other invalid counts become null."
    }

    model = %{
      nullable(text())
      | description:
          "Empty values and values containing U+0000 are stored as null. Truncated to 200 characters."
    }

    fields = %{
      amount_nano: Schemas.integer(0),
      input_tokens: count,
      output_tokens: count,
      cache_read_tokens: count,
      cache_write_tokens: count,
      model: model,
      estimate: nullable(Schemas.boolean())
    }

    write(:report_spend, "SpendReceipt", [:id], object(fields, [:amount_nano]))
  end

  def open_api_operation(:mint_token) do
    schema = object(%{run: Schemas.integer(1)}, [:run])

    write(:mint_runner_token, "IssuedToken", [:id], schema,
      status: 201,
      description:
        "Runtime only. Send the launch generation assigned as MATARA_RUN. " <>
          "The token is bound to the Work Item and its Extension caller generation. " <>
          "Finished items return 409."
    )
  end

  defp session_body(status, fields, required \\ []) do
    fields = Map.merge(fields, %{status: enum([status]), run: counter(0)})
    object(fields, [:status, :run | required])
  end
end
