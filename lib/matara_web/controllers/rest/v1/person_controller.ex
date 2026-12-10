defmodule MataraWeb.Rest.V1.PersonController do
  use MataraWeb.Rest.Controller

  alias Matara.Accounts
  alias MataraWeb.Rest.{Operations, Schemas}

  plug :require_json_object

  def index(conn, scope, params),
    do: respond(conn, Accounts.list_people(scope, page_params(params)))

  def create(conn, scope, _params),
    do: respond(conn, Accounts.create_person(scope, conn.body_params), :created)

  def show(conn, scope, %{id: id}), do: respond(conn, Accounts.get_person(scope, id))

  def open_api_operation(:index),
    do: %{
      Operations.page(:list_people, "Person", [])
      | description: "Owner only. Ordered by ID."
    }

  def open_api_operation(:create) do
    Operations.write(
      :create_person,
      "Person",
      [],
      Schemas.object(
        %{email: Schemas.text(160), role: %{Schemas.person_role() | default: "viewer"}},
        [:email]
      ),
      status: 201,
      description: "Owner only. Creates a person with the Viewer role by default."
    )
  end

  def open_api_operation(:show),
    do: %{
      Operations.read(:get_person, "Person", [:id])
      | description: "Visible to Owners, Admins and the person."
    }
end
