defmodule Matara.AcceptanceFixtures do
  import ExUnit.Assertions
  import Phoenix.ConnTest
  import Plug.Conn

  alias Matara.{Accounts, Repo}
  alias Matara.Accounts.AccessToken

  @endpoint MataraWeb.Endpoint
  @rest "/rest/v1"

  def person(role) do
    user = Matara.AccountsFixtures.user_fixture()
    user |> Ecto.Changeset.change(role: role) |> Repo.update!()
  end

  def owner_fixture do
    owner = person(:owner)

    {owner, person_token(owner).token}
  end

  def person_token(user) do
    token = :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)
    digest = :crypto.hash(:sha256, token)
    stored = Repo.insert!(%AccessToken{kind: :person, subject_id: user.id, digest: digest})
    %{id: stored.id, token: token}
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
