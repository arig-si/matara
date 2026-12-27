defmodule MataraWeb.WorkerApi.V1.FileControllerTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AttachmentsFixtures

  alias Matara.AcceptanceFixtures
  alias Matara.Access

  @moduletag :tmp_dir

  setup :attachments_floor

  setup ctx do
    {_work_order, _root, supplier} = submit_attached(ctx)
    {:ok, %{token: token}} = Access.create_token(%{principal: supplier.principal})
    %{conn: authorize(ctx.conn, token)}
  end

  describe "show" do
    test "downloads an input File of the Worker's Work Item", %{conn: conn, input: input} do
      conn = get(conn, ~p"/worker/v1/files/#{input}")
      assert response(conn, 200) == "input"
      assert get_resp_header(conn, "etag") == [~s("#{input}")]
    end

    test "renders 404 for a File that is not an input of it", %{conn: conn, other: other} do
      conn = get(conn, ~p"/worker/v1/files/#{other}")
      assert json_response(conn, 404)
    end

    test "refuses a user's token", %{conn: conn, input: input} do
      {_user, token} = AcceptanceFixtures.owner_fixture()
      conn = conn |> authorize(token) |> get(~p"/worker/v1/files/#{input}")
      assert json_response(conn, 401)
    end
  end
end
