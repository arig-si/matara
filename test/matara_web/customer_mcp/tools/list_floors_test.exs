defmodule MataraWeb.CustomerMcp.Tools.ListFloorsTest do
  use Matara.DataCase, async: true

  alias Anubis.Server.Frame
  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.CrossContext
  alias MataraWeb.CustomerMcp.Tools.ListFloors

  test "a Viewer lists Floors by UUID using an exclusive cursor and a null last cursor" do
    owner = scope(:owner)
    viewer = scope(:viewer)

    floors =
      for name <- ["West", "East"] do
        assert {:ok, floor} = CrossContext.create_floor(owner, %{"name" => name})
        floor
      end

    [first, last] = Enum.sort_by(floors, & &1.id)

    for {params, expected_floor, cursor} <- [
          {%{limit: 1}, first, first.id},
          {%{limit: 1, after: first.id}, last, nil}
        ] do
      assert %{
               isError: false,
               structured_content: %{
                 data: [
                   %{
                     id: expected_floor.id,
                     name: expected_floor.name,
                     top_group_name: expected_floor.top_group_name,
                     default_revision_id: expected_floor.default_revision_id,
                     default_revision_number: 1
                   }
                 ],
                 next_after: cursor
               }
             } == viewer |> execute(params) |> Map.take([:isError, :structured_content])
    end

    assert %{structured_content: %{data: [], next_after: nil}} =
             execute(viewer, %{limit: 50, after: last.id})
  end

  test "a cursor that is not a UUID is a tool error on its field" do
    assert %{
             isError: true,
             structured_content: %{code: :invalid_input, fields: %{after: ["is invalid"]}}
           } = execute(scope(:viewer), %{limit: 50, after: "bad"})
  end

  defp execute(scope, params) do
    frame = Frame.new(%{current_scope: scope})
    assert {:reply, response, ^frame} = ListFloors.execute(params, frame)
    response
  end

  defp scope(role), do: role |> AcceptanceFixtures.user() |> Accounts.scope_for_user()
end
