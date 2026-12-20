defmodule MataraWeb.Rest.V1.BlockerController do
  use MataraWeb.Rest.Controller

  alias Matara.Work
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas

  plug :require_json_object

  def clear(conn, scope, %{item_id: item_id, id: id}) do
    with {:ok, work_order, version} <-
           Work.clear_blocker(scope, item_id, id, conn.body_params),
         :ok <- Work.await_blockers(work_order.id, version),
         {:ok, blocker} <- Work.fetch_blocker(scope, item_id, id),
         do: render(conn, :show, blocker: blocker)
  end

  def open_api_operation(:clear) do
    schema = Schemas.object(%{reason: Schemas.nullable(Schemas.text(100_000))}, [])
    path = [item_id: Schemas.work_item_id(), id: Schemas.work_id("blk")]

    Operations.write(:clear_blocker, "Blocker", path, schema,
      description: "A member or the customer clears a Blocker."
    )
  end
end
