defmodule MataraWeb.Rest.V1.TokenController do
  use MataraWeb.Rest.Controller

  alias Matara.{Accounts, CrossContext}
  alias MataraWeb.Rest.{Operations, Schemas}

  plug :require_json_object

  def create(conn, scope, _params),
    do: respond(conn, Accounts.issue_token(scope, conn.body_params), :created)

  def delete(conn, scope, %{id: id}) do
    case CrossContext.revoke_token(scope, id) do
      {:error, :forbidden} = error -> error
      {:error, _reason} -> {:error, :not_found}
      {:ok, token} -> render(conn, :show, token: token)
    end
  end

  def open_api_operation(:create) do
    Operations.write(
      :issue_token,
      "IssuedToken",
      [],
      Schemas.object(%{kind: Schemas.enum(["person"]), subject_id: Schemas.id()}),
      status: 201,
      description:
        "Owner only. Issues a new bearer and revokes all previous bearers for the person."
    )
  end

  def open_api_operation(:delete), do: Operations.write(:revoke_token, "Token", [:id], nil)
end
