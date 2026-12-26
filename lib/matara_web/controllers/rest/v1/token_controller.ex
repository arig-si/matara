defmodule MataraWeb.Rest.V1.TokenController do
  use MataraWeb.Rest.Controller

  alias Matara.Accounts
  alias Matara.CrossContext
  alias Matara.OpenApiSchema.IssuedTokenResponse
  alias Matara.OpenApiSchema.TokenResponse
  alias MataraWeb.Rest.Errors
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas

  plug :require_json_object

  def create(conn, scope, _params) do
    respond(
      conn,
      Accounts.create_access_token(scope, conn.body_params),
      :created,
      IssuedTokenResponse
    )
  end

  def delete(conn, scope, %{id: id}) do
    case CrossContext.revoke_token(scope, id) do
      {:error, :unsupported_principal} ->
        Errors.invalid(conn, %{id: ["names a token that cannot be revoked here"]})

      result ->
        respond(conn, result, :ok, TokenResponse)
    end
  end

  def open_api_operation(:create) do
    Operations.write(
      :issue_token,
      "IssuedToken",
      [],
      Schemas.object(%{kind: Schemas.enum(["user"]), subject_id: Schemas.id()}),
      status: 201,
      description:
        "Owner only. Issues a new bearer and revokes all previous bearers for the user."
    )
  end

  def open_api_operation(:delete), do: Operations.write(:revoke_token, "Token", [:id], nil)
end
