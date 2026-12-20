defmodule MataraWeb.Rest.V1.FloorControllerTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures
  import OpenApiSpex.TestAssertions

  test "Floors match the API document" do
    {_, token} = owner_fixture()

    created = request(token, :post, "/floors", %{"name" => "Deliveries"})
    assert %{"data" => %{"id" => id} = floor} = json_response(created, 201)
    assert %{"name" => "Deliveries", "top_group_name" => "deliveries"} = floor
    assert_operation_response(created, "create_floor")

    list = request(token, :get, "/floors")
    assert %{"data" => [^floor], "next_after" => nil} = json_response(list, 200)
    assert_operation_response(list, "list_floors")

    renamed = request(token, :patch, "/floors/#{id}", %{"name" => "Returns"})
    assert %{"data" => %{"id" => ^id, "name" => "Returns"}} = json_response(renamed, 200)
    assert_operation_response(renamed, "rename_floor")

    deleted = request(token, :delete, "/floors/#{id}")
    assert %{"data" => %{"id" => ^id}} = json_response(deleted, 200)
    assert_operation_response(deleted, "delete_floor")
  end
end
