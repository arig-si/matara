defmodule MataraWeb.Rest.V1.StationGroupControllerTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures
  import OpenApiSpex.TestAssertions

  test "Station Groups match the API document" do
    {_, token} = owner_fixture()
    floor = resource(token, :post, "/floors", %{"name" => "Deliveries"})
    path = "/revisions/#{floor["default_revision_id"]}/groups"

    list = request(token, :get, path)
    assert %{"data" => [%{"id" => top, "parent_group_id" => nil}]} = json_response(list, 200)
    assert_operation_response(list, "list_groups")

    created = request(token, :post, path, %{"name" => "packing", "parent_group_id" => top})

    assert %{"data" => %{"id" => id, "name" => "packing", "parent_group_id" => ^top}} =
             json_response(created, 201)

    assert_operation_response(created, "create_group")

    updated = request(token, :patch, "/groups/#{id}", %{"position" => 2})
    assert %{"data" => %{"id" => ^id, "position" => 2}} = json_response(updated, 200)
    assert_operation_response(updated, "update_group")
  end
end
