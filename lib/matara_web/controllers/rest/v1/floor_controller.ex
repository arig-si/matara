defmodule MataraWeb.Rest.V1.FloorController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Operations, only: [write: 4, write: 5]

  alias Matara.CrossContext
  alias Matara.Floors
  alias Matara.Revisions
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas

  plug :require_json_object

  def index(conn, scope, params),
    do: respond(conn, CrossContext.list_floors(scope, page_params(params)))

  def create(conn, scope, _params) do
    with {:ok, floor} <- CrossContext.create_floor(scope, conn.body_params),
         do: conn |> put_status(:created) |> render_floor(scope, floor)
  end

  def update(conn, scope, %{id: id}) do
    floor = Floors.get_floor!(scope, id)

    with {:ok, floor} <- CrossContext.update_floor(scope, floor, conn.body_params),
         do: render_floor(conn, scope, floor)
  end

  def delete(conn, scope, %{id: id}) do
    floor = Floors.get_floor!(scope, id)

    with {:ok, floor} <- CrossContext.delete_floor(scope, floor),
         do: render_floor(conn, scope, floor)
  end

  defp render_floor(conn, scope, floor) do
    revision = Revisions.get_revision!(scope, floor.default_revision_id)
    render(conn, :show, floor: floor, default_revision: revision)
  end

  def open_api_operation(:index), do: Operations.page(:list_floors, "Floor", [])

  def open_api_operation(:create) do
    schema =
      Schemas.object(%{name: Schemas.required_text(200), top_group_name: Schemas.key()}, [:name])

    write(:create_floor, "Floor", [], schema,
      status: 201,
      description: "Creates an empty Revision 1 and makes it the Default Revision."
    )
  end

  def open_api_operation(:update) do
    schema =
      Schemas.object(%{name: Schemas.required_text(200), default_revision_id: Schemas.id()}, [])

    write(:rename_floor, "Floor", [:id], schema,
      summary: "Update Floor name or Default Revision",
      description: "The Default Revision must belong to the Floor and be complete."
    )
  end

  def open_api_operation(:delete), do: write(:delete_floor, "Floor", [:id], nil)
end
