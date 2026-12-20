defmodule MataraWeb.Rest.WorkbenchProvidersTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures
  import OpenApiSpex.TestAssertions

  alias Matara.Access.Tokens

  @path "/workbench-providers"

  setup do
    {user, owner} = owner_fixture()
    %{"id" => floor} = resource(owner, :post, "/floors", %{"name" => "Studio Floor"})
    %{user: user, owner: owner, floor: floor}
  end

  test "an Owner issues, lists and revokes a Workbench Provider's tokens", ctx do
    %{"id" => id} = provider = resource(ctx.owner, :post, @path, %{"name" => "Studio"})
    tokens_path = "#{@path}/#{id}/tokens"

    issued = request(ctx.owner, :post, tokens_path, %{"name" => "home-gpu"})
    assert_operation_response(issued, "issue_workbench_provider_token")

    assert %{"data" => %{"token" => raw, "issued_at" => issued_at} = first} =
             json_response(issued, 201)

    assert {:ok, issued_at, 0} = DateTime.from_iso8601(issued_at)
    assert abs(DateTime.diff(DateTime.utc_now(), issued_at)) < 60

    second = resource(ctx.owner, :post, tokens_path, %{"name" => "attic"})
    refute second["token"] == raw

    list = request(ctx.owner, :get, tokens_path)
    assert_operation_response(list, "list_workbench_provider_tokens")
    assert json_response(list, 200)["data"] == Enum.map([first, second], &Map.delete(&1, "token"))

    assert resource(ctx.owner, :get, "#{@path}/#{id}") == provider
    assert raw |> request(:get, @path) |> json_response(401)

    revoked = request(ctx.owner, :delete, "/tokens/#{first["id"]}")
    assert_operation_response(revoked, "revoke_token")

    assert json_response(revoked, 200)["data"] ==
             %{"id" => first["id"], "kind" => "workbench_provider", "subject_id" => id}

    assert [%{"name" => "attic"}] = resource(ctx.owner, :get, tokens_path)
    assert ctx.owner |> request(:delete, "/tokens/#{first["id"]}") |> json_response(404)
  end

  test "only Owners may manage Workbench Providers", ctx do
    %{"id" => id} = resource(ctx.owner, :post, @path, %{"name" => "Studio"})
    admin = user_token(user(:admin)).token

    assert admin |> request(:get, @path) |> json_response(403)
    assert admin |> request(:post, @path, %{"name" => "Other"}) |> json_response(403)
    assert_error_sent 403, fn -> request(admin, :get, "#{@path}/#{id}") end
    assert_error_sent 403, fn -> request(admin, :patch, "#{@path}/#{id}", %{}) end
    assert_error_sent 403, fn -> request(admin, :delete, "#{@path}/#{id}") end
    assert nil |> request(:get, @path) |> json_response(401)

    tokens_path = "#{@path}/#{id}/tokens"
    %{"id" => token_id} = resource(ctx.owner, :post, tokens_path, %{"name" => "home-gpu"})

    assert_error_sent 403, fn -> request(admin, :get, tokens_path) end
    assert_error_sent 403, fn -> request(admin, :post, tokens_path, %{"name" => "laptop"}) end
    assert admin |> request(:delete, "/tokens/#{token_id}") |> json_response(403)
    assert {:ok, _} = Tokens.fetch(token_id)
  end
end
