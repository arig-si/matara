defmodule MataraWeb.Rest.V1.BlockerController do
  use MataraWeb.Rest.Controller

  alias Matara.Work
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas

  plug :require_json_object

  def create(conn, scope, %{item_id: item_id}) do
    with {:ok, blocker} <- Work.raise_blocker(scope, item_id, conn.body_params) do
      conn |> put_status(:created) |> render(:show, blocker: blocker)
    end
  end

  def clear(conn, scope, %{item_id: item_id, id: id}) do
    with {:ok, blocker} <- Work.clear_blocker(scope, item_id, id, conn.body_params),
         do: render(conn, :show, blocker: blocker)
  end

  def open_api_operation(:create) do
    schema =
      Schemas.object(
        %{
          id: Schemas.work_id("blk"),
          reason: Schemas.required_text(100),
          detail: Schemas.nullable(Schemas.text(20_000))
        },
        [:reason]
      )

    Operations.write(:raise_blocker, "Blocker", [:item_id], schema,
      status: 201,
      description:
        "The Worker of the Work Item raises a Blocker on it. Giving an id makes the raise " <>
          "idempotent."
    )
  end

  def open_api_operation(:clear) do
    schema = Schemas.object(%{reason: Schemas.nullable(Schemas.text(100_000))}, [])

    Operations.write(:clear_blocker, "Blocker", [:item_id, :id], schema,
      description: "A member, the customer or the Worker of the Work Item clears a Blocker."
    )
  end
end
