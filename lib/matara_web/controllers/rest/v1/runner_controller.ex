defmodule MataraWeb.Rest.V1.RunnerController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Operations, only: [write: 4, write: 5]
  import MataraWeb.Rest.Schemas, only: [nullable: 1, object: 2, text: 0]

  alias Matara.Runtime
  alias Matara.Work
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas
  alias OpenApiSpex.Schema

  plug :require_json_object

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

  def open_api_operation(:show), do: Operations.read(:agent_view, "AgentView", [:id])

  def open_api_operation(:read_inbox) do
    write(:read_inbox, "Inbox", [:id], nil,
      description: "Reads and marks up to 100 entries for the runner's Work Item, oldest first."
    )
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
end
