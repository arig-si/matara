defmodule MataraWeb.CustomerMcp.Tools.ListFloorsTest do
  use MataraWeb.CustomerMcpCase, async: true

  alias MataraWeb.CustomerMcp.Tools.ListFloors

  test "pages through the Floors" do
    viewer = user(:viewer)
    [first, last] = Enum.sort_by([floor_fixture("West"), floor_fixture("East")], & &1.id)

    assert {:ok, %{"data" => [floor], "next_after" => cursor}} =
             call_tool(ListFloors, viewer, %{"limit" => 1})

    assert floor == %{
             "id" => to_string(first.id),
             "name" => first.name,
             "top_group_name" => first.top_group_name,
             "default_revision_id" => to_string(first.default_revision_id)
           }

    assert {:ok, %{"data" => [%{"id" => id}], "next_after" => nil}} =
             call_tool(ListFloors, viewer, %{"after" => cursor})

    assert id == to_string(last.id)
  end

  test "refuses a cursor that is not a Floor id" do
    assert {:error,
            %{"code" => "invalid_input", "fields" => %{"after" => ["has invalid format"]}}} =
             call_tool(ListFloors, user(:viewer), %{"after" => "bad"})
  end
end
