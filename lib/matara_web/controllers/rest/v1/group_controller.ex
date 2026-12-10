defmodule MataraWeb.Rest.V1.GroupController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Operations, only: [write: 5]

  alias Matara.Revisions
  alias MataraWeb.Rest.{Operations, Schemas}

  plug :require_json_object

  def index(conn, scope, %{id: id} = params),
    do: respond(conn, Revisions.list_groups(scope, id, page_params(params)))

  def create(conn, scope, %{id: id}),
    do: respond(conn, Revisions.create_group(scope, id, conn.body_params), :created)

  def update(conn, scope, %{id: id}),
    do: respond(conn, Revisions.update_group(scope, id, conn.body_params))

  def delete(conn, scope, %{id: id}),
    do: respond(conn, Revisions.delete_group(scope, id))

  def open_api_operation(:index), do: Operations.page(:list_groups, "Group", [:id])

  def open_api_operation(:create) do
    fields =
      Schemas.group_fields()
      |> Map.delete(:root_station_id)
      |> Map.put(:parent_group_id, Schemas.id())

    schema = Schemas.object(fields, [:name, :parent_group_id])
    write(:create_group, "Group", [:id], schema, status: 201)
  end

  def open_api_operation(:update) do
    schema = Schemas.object(Map.delete(Schemas.group_fields(), :name), [])

    write(:update_group, "Group", [:id], schema,
      description: "If provided, the Root Station must belong directly to this group."
    )
  end

  def open_api_operation(:delete) do
    write(:delete_group, "Group", [:id], nil,
      description: "Deletes an empty group below the top group of an editable Revision."
    )
  end
end
