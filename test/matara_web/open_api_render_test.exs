defmodule MataraWeb.OpenApiRenderTest do
  use Matara.DataCase, async: true

  import Matara.WorkFixtures
  import MataraWeb.OpenApiRender

  alias Matara.OpenApiSchema.FloorResponse
  alias OpenApiSpex.Schema

  test "renders an entity in the shape its schema declares" do
    floor = floor_fixture("North")

    assert render(floor) == %{
             "id" => to_string(floor.id),
             "name" => "North",
             "top_group_name" => floor.top_group_name,
             "default_revision_id" => to_string(floor.default_revision_id)
           }

    assert render([floor]) == [render(floor)]
  end

  test "renders only the properties of the named shape" do
    floor = floor_fixture("North")

    assert render(floor, FloorResponse) == render(floor)

    assert render(floor, %Schema{type: :object, properties: %{name: %Schema{type: :string}}}) ==
             %{"name" => "North"}
  end
end
