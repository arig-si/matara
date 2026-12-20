defmodule Matara.AcceptanceFixtures do
  @moduledoc false
  import ExUnit.Assertions
  import Phoenix.ConnTest
  import Plug.Conn

  alias Matara.Access.AccessToken
  alias Matara.Access.Tokens
  alias Matara.Accounts
  alias Matara.Accounts.UserPrincipal
  alias Matara.Repo

  @endpoint MataraWeb.Endpoint
  @rest "/rest/v1"
  @runtime_api "/runtime/v1"
  @item_commands ~w(/amend /accept /reject /cancel /change-budget /retry)

  def user(role) do
    user = Matara.AccountsFixtures.user_fixture()
    user |> Ecto.Changeset.change(role: role) |> Repo.update!()
  end

  def owner_fixture do
    owner = user(:owner)

    {owner, user_token(owner).token}
  end

  def user_token(user) do
    principal = UserPrincipal.to_principal(%UserPrincipal{user_id: user.id})
    {:ok, token} = Tokens.create(%AccessToken{principal: principal})
    %{id: token.id, token: token.token}
  end

  def runtime_fixture(user) do
    assert {:ok, %{token: token}} = Accounts.issue_runtime_token(user.email)
    token
  end

  def runner_token_fixture(runtime, work_item_id) do
    runtime_resource(runtime, :post, "/items/#{work_item_id}/runner-token", %{"run" => 1})[
      "token"
    ]
  end

  def request(token, method, path, body \\ %{}), do: send_json(token, method, @rest <> path, body)

  def runtime_request(token, method, path, body \\ %{}),
    do: send_json(token, method, @runtime_api <> path, body)

  def resource(token, method, path, body \\ %{}),
    do: data(request(token, method, path, body), method, path)

  def runtime_resource(token, method, path, body \\ %{}),
    do: data(runtime_request(token, method, path, body), method, path)

  defp send_json(token, method, path, body) do
    encoded_body = if method == :get, do: nil, else: JSON.encode!(body)

    build_conn()
    |> put_req_header("accept", "application/json")
    |> put_req_header("content-type", "application/json")
    |> put_req_header("authorization", "Bearer #{token}")
    |> dispatch(@endpoint, method, path, encoded_body)
  end

  defp data(conn, method, path) do
    status =
      if method == :post and not String.ends_with?(path, @item_commands), do: 201, else: 200

    assert %{"data" => data} = json_response(conn, status)
    data
  end
end
