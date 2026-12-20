defmodule MataraWeb.Rest.V1.WorkbenchProviderControllerTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures
  import OpenApiSpex.TestAssertions

  alias Matara.Access.Tokens

  @path "/workbench-providers"

  setup do
    {_user, owner} = owner_fixture()
    %{"id" => floor} = resource(owner, :post, "/floors", %{"name" => "Studio Floor"})
    %{owner: owner, floor: floor}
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

  test "a malformed Workbench Provider id is a bad request", ctx do
    assert_error_sent 400, fn -> request(ctx.owner, :get, "#{@path}/nonsense") end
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
end
