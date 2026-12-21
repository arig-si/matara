defmodule MataraWeb.WorkerApi.V1.SpendController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Operations, only: [write: 4]
  import MataraWeb.Rest.Schemas, only: [nullable: 1, object: 2, text: 0]

  alias Matara.Work
  alias MataraWeb.Rest.Schemas
  alias OpenApiSpex.Schema

  plug :require_json_object

  def create(conn, scope, _params) do
    id = scope.subject_id

    with {:ok, work_order, version} <- Work.report_spend(scope, id, conn.body_params),
         :ok <- Work.await_work_items(work_order.id, version),
         do: render(conn, :spend, item: Work.get_work_item!(scope, id))
  end

  def open_api_operation(:create) do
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

    write(:report_spend, "WorkItem", [], object(fields, [:amount_nano]))
  end
end
