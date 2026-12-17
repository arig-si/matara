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

  test "an Owner creates, lists, shows, updates and deletes a Workbench Provider", ctx do
    grants = [%{"floor_id" => ctx.floor}]

    created =
      request(ctx.owner, :post, @path, %{"name" => "Studio", "floor_grants" => grants})

    assert_operation_response(created, "create_workbench_provider")

    assert %{"data" => %{"id" => id, "floor_grants" => ^grants} = provider} =
             json_response(created, 201)

    assert id =~ ~r/\Awprv_[0-7][0-9a-hjkmnp-tv-z]{25}\z/

    bare = resource(ctx.owner, :post, @path, %{"name" => "Attic"})
    assert %{"floor_grants" => []} = bare

    list = request(ctx.owner, :get, @path)
    assert_operation_response(list, "list_workbench_providers")
    assert json_response(list, 200) == %{"data" => [bare, provider]}

    shown = request(ctx.owner, :get, "#{@path}/#{id}")
    assert_operation_response(shown, "get_workbench_provider")
    assert json_response(shown, 200)["data"] == provider

    renamed = request(ctx.owner, :patch, "#{@path}/#{id}", %{"name" => "Home GPU"})
    assert_operation_response(renamed, "update_workbench_provider")

    assert %{"name" => "Home GPU", "floor_grants" => ^grants} =
             json_response(renamed, 200)["data"]

    cleared = resource(ctx.owner, :patch, "#{@path}/#{id}", %{"floor_grants" => []})
    assert cleared["floor_grants"] == []

    deleted = request(ctx.owner, :delete, "#{@path}/#{id}")
    assert_operation_response(deleted, "delete_workbench_provider")
    assert json_response(deleted, 200)["data"] == cleared
    assert_error_sent 404, fn -> request(ctx.owner, :get, "#{@path}/#{id}") end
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

  test "deleting a Workbench Provider revokes only its tokens", ctx do
    %{"id" => id} = resource(ctx.owner, :post, @path, %{"name" => "Studio"})
    %{"id" => other} = resource(ctx.owner, :post, @path, %{"name" => "Attic"})

    tokens =
      for name <- ["home-gpu", "laptop"],
          do: resource(ctx.owner, :post, "#{@path}/#{id}/tokens", %{"name" => name})

    kept = resource(ctx.owner, :post, "#{@path}/#{other}/tokens", %{"name" => "home-gpu"})

    resource(ctx.owner, :delete, "#{@path}/#{id}")
    assert %{success: 1} = Oban.drain_queue(queue: :default, with_safety: false)

    for %{"id" => token_id} <- tokens,
        do: assert(Tokens.fetch(token_id) == {:error, :not_found})

    assert {:ok, _} = Tokens.fetch(kept["id"])
  end

  test "a Workbench Provider ID in a path that is not a wprv_ ID is not found", ctx do
    %{"id" => id} = resource(ctx.owner, :post, @path, %{"name" => "Studio"})
    "wprv_" <> suffix = id
    uuid = id |> TypeID.from_string!() |> TypeID.uuid()

    for bad <- ["junk", uuid, suffix, "wi_" <> suffix, String.upcase(id)] do
      for {method, path, body} <- [
            {:get, "", %{}},
            {:patch, "", %{"name" => "Other"}},
            {:delete, "", %{}},
            {:get, "/tokens", %{}},
            {:post, "/tokens", %{"name" => "home-gpu"}}
          ] do
        assert_error_sent 404, fn ->
          request(ctx.owner, method, "#{@path}/#{bad}#{path}", body)
        end
      end
    end

    assert %{"name" => "Studio"} = resource(ctx.owner, :get, "#{@path}/#{id}")
  end

  test "rejects a token without a valid name", ctx do
    %{"id" => id} = resource(ctx.owner, :post, @path, %{"name" => "Studio"})

    for attrs <- [%{}, %{"name" => ""}, %{"name" => String.duplicate("a", 201)}] do
      assert %{"errors" => %{"name" => [_]}} =
               ctx.owner |> request(:post, "#{@path}/#{id}/tokens", attrs) |> json_response(422)
    end
  end

  test "rejects invalid attributes", ctx do
    assert %{"errors" => %{"name" => [_]}} =
             ctx.owner |> request(:post, @path, %{}) |> json_response(422)

    assert %{"errors" => %{"floor_grants" => [_]}} =
             ctx.owner
             |> request(:post, @path, %{
               "name" => "Studio",
               "floor_grants" => [%{"floor_id" => Ecto.UUID.generate()}]
             })
             |> json_response(422)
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
