defmodule MataraWeb.Rest.V1.BlockerController do
  use MataraWeb.Rest.Controller

  alias Matara.Work
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas

  plug :require_json_object

  def clear(conn, scope, %{item_id: item_id, id: id}) do
    with {:ok, blocker} <- Work.clear_blocker(scope, item_id, id, conn.body_params),
         do: render(conn, :show, blocker: blocker)
  end

  def open_api_operation(:clear) do
    schema = Schemas.object(%{reason: Schemas.nullable(Schemas.text(100_000))}, [])

    Operations.write(:clear_blocker, "Blocker", [:item_id, :id], schema,
      description: "A member, the customer or the Worker of the Work Item clears a Blocker."
    )
  end
end
