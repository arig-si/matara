defmodule MataraWeb.Rest.V1.TokenController do
  use MataraWeb.Rest.Controller

  alias Matara.Accounts
  alias Matara.CrossContext
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas

  plug :require_json_object

  def create(conn, scope, _params) do
    with {:ok, token} <- Accounts.create_access_token(scope, conn.body_params),
         do: conn |> put_status(:created) |> render(:create, token: token)
  end

  def delete(conn, scope, %{id: id}) do
    case CrossContext.revoke_token(scope, id) do
      {:error, :forbidden} = error -> error
      {:error, {:forbidden, _}} = error -> error
      {:error, :not_found} = error -> error
      {:error, :work_item_not_found} -> {:error, :not_found}
      {:ok, token} -> render(conn, :show, token: token)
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
