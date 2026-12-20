defmodule MataraWeb.Rest.V1.WorkbenchProviderTokenControllerTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures

  @path "/workbench-providers"

  setup do
    {_user, owner} = owner_fixture()
    %{owner: owner}
  end

  test "rejects a token without a valid name", ctx do
    %{"id" => id} = resource(ctx.owner, :post, @path, %{"name" => "Studio"})

    for attrs <- [%{}, %{"name" => ""}, %{"name" => String.duplicate("a", 201)}] do
      assert %{"errors" => %{"name" => [_]}} =
               ctx.owner |> request(:post, "#{@path}/#{id}/tokens", attrs) |> json_response(422)
    end
  end
end
