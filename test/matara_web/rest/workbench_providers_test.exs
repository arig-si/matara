defmodule MataraWeb.Rest.WorkbenchProvidersTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures
  import OpenApiSpex.TestAssertions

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
  end
end
