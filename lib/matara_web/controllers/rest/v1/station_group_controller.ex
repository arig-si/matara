defmodule MataraWeb.Rest.V1.StationGroupController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Operations, only: [write: 5]

  alias Matara.Revisions
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas

  plug :require_json_object

  def index(conn, scope, %{id: id} = params) do
    with {:ok, page} <- Revisions.list_groups(scope, id, page_params(params)),
         do: json(conn, as_page(page))
  end

  def create(conn, scope, %{id: id}) do
    revision = Revisions.get_revision!(scope, id)
    attrs = Map.put(conn.body_params, "revision_id", revision.id)

    with {:ok, group} <- Revisions.create_group(scope, attrs),
         do: conn |> put_status(:created) |> json(as_data(group))
  end

  def update(conn, scope, %{id: id}) do
    group = Revisions.get_group!(scope, id)

    with {:ok, group} <- Revisions.update_group(scope, group, conn.body_params),
         do: json(conn, as_data(group))
  end

  def delete(conn, scope, %{id: id}) do
    group = Revisions.get_group!(scope, id)

    with {:ok, group} <- Revisions.delete_group(scope, group),
         do: json(conn, as_data(group))
  end

  def open_api_operation(:index),
    do: Operations.page(:list_groups, "StationGroup", id: Schemas.revision_id())

  def open_api_operation(:create) do
    fields =
      Schemas.group_fields()
      |> Map.delete(:root_station_id)
      |> Map.put(:parent_group_id, Schemas.id())

    schema = Schemas.object(fields, [:name, :parent_group_id])
    write(:create_group, "StationGroup", [id: Schemas.revision_id()], schema, status: 201)
  end

  def open_api_operation(:update) do
    schema = Schemas.object(Map.delete(Schemas.group_fields(), :name), [])

    write(:update_group, "StationGroup", [:id], schema,
      description: "If provided, the Root Station must belong directly to this group."
    )
  end

  def open_api_operation(:delete) do
    write(:delete_group, "StationGroup", [:id], nil,
      description: "Deletes an empty group below the top group of an editable Revision."
    )
  end
end
