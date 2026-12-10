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

  def request(token, method, path, body \\ %{}) do
    encoded_body = if method == :get, do: nil, else: JSON.encode!(body)

    build_conn()
    |> put_req_header("accept", "application/json")
    |> put_req_header("content-type", "application/json")
    |> put_req_header("authorization", "Bearer #{token}")
    |> dispatch(@endpoint, method, @rest <> path, encoded_body)
  end

  def resource(token, method, path, body \\ %{}) do
    status = if method == :post and not String.contains?(path, "/actions/"), do: 201, else: 200
    assert %{"data" => data} = token |> request(method, path, body) |> json_response(status)
    data
  end
end
