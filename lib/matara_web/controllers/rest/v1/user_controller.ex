defmodule MataraWeb.Rest.V1.UserController do
  use MataraWeb.Rest.Controller

  alias Matara.Accounts
  alias Matara.OpenApiSchema.CreatedUserResponse
  alias Matara.OpenApiSchema.UserResponse
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas

  @user UserResponse.schema().properties

  plug :require_json_object

  def index(conn, scope, params),
    do: respond(conn, Accounts.list_users(scope, page_params(params)), :ok, UserResponse)

  def create(conn, scope, _params) do
    respond(conn, Accounts.create_user(scope, conn.body_params), :created, CreatedUserResponse)
  end

  def show(conn, scope, %{id: id}),
    do: respond(conn, {:ok, Accounts.get_user!(scope, id)}, :ok, UserResponse)

  def open_api_operation(:index),
    do: %{Operations.page(:list_users, "User", []) | description: "Owner only. Ordered by ID."}

  def open_api_operation(:create) do
    Operations.write(
      :create_user,
      "CreatedUser",
      [],
      Schemas.object(
        %{email: @user.email, role: %{@user.role | default: "viewer"}},
        [:email]
      ),
      status: 201,
      description:
        "Owner only. Creates a confirmed user with the Viewer role by default. " <>
          "The generated password is returned only in this response."
    )
  end

  def open_api_operation(:show),
    do: %{
      Operations.read(:get_user, "User", [:id])
      | description: "Visible to Owners, Admins and the user."
    }
end
