defmodule MataraWeb.Rest.V1.AskControllerTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures
  import OpenApiSpex.TestAssertions

  alias Matara.CrossContext
  alias Matara.Work

  @answer_attrs JSON.encode!(%{"answer" => "Use the latest release."})
  @invalid_attrs JSON.encode!(%{"answer" => nil})

  setup :create_ask

  setup %{conn: conn, owner: owner} do
    {:ok, conn: authorized(conn, owner)}
  end

  describe "index" do
    test "lists the Asks of a Work Order", %{conn: conn, order: order, ask: ask} do
      conn = get(conn, ~p"/rest/v1/orders/#{order}/asks")

      assert %{"data" => [%{"id" => ^ask, "state" => "open"}], "next_after" => nil} =
               json_response(conn, 200)

      assert_operation_response(conn, "list_asks")
    end

    test "lists only the Asks addressed to the caller", %{conn: conn, order: order, ask: ask} do
      conn = get(conn, ~p"/rest/v1/orders/#{order}/asks?addressed_to=me")
      assert [%{"id" => ^ask}] = json_response(conn, 200)["data"]

      member = user_token(user(:member)).token

      conn =
        get(authorized(build_conn(), member), ~p"/rest/v1/orders/#{order}/asks?addressed_to=me")

      assert json_response(conn, 200)["data"] == []
    end

    test "renders errors when the filter is invalid", %{conn: conn, order: order} do
      conn = get(conn, ~p"/rest/v1/orders/#{order}/asks?state=nonsense")
      assert json_response(conn, 422)["errors"] != %{}
    end
  end

  describe "answer ask" do
    test "renders the Ask when the answer is valid", %{conn: conn, order: order, ask: ask} do
      conn = put(conn, ~p"/rest/v1/asks/#{ask}/answer", @answer_attrs)
      assert %{"id" => ^ask, "state" => "answered"} = json_response(conn, 200)["data"]
      assert_operation_response(conn, "answer_ask")

      conn = get(conn, ~p"/rest/v1/orders/#{order}/asks?state=answered")
      assert [%{"id" => ^ask}] = json_response(conn, 200)["data"]
    end

    test "renders errors when the answer is invalid", %{conn: conn, ask: ask} do
      conn = put(conn, ~p"/rest/v1/asks/#{ask}/answer", @invalid_attrs)
      assert %{"answer" => [_]} = json_response(conn, 422)["errors"]
    end

    test "refuses a second answer", %{conn: conn, ask: ask} do
      conn = put(conn, ~p"/rest/v1/asks/#{ask}/answer", @answer_attrs)
      assert json_response(conn, 200)

      conn = conn |> recycle() |> put_req_header("content-type", "application/json")
      conn = put(conn, ~p"/rest/v1/asks/#{ask}/answer", @answer_attrs)
      assert json_response(conn, 409)
    end

    test "refuses a member who did not submit the Work Order", %{ask: ask} do
      member = user_token(user(:member)).token
      conn = put(authorized(build_conn(), member), ~p"/rest/v1/asks/#{ask}/answer", @answer_attrs)
      assert json_response(conn, 403)
    end
  end

  defp create_ask(_) do
    {user, owner} = owner_fixture()
    %{"id" => floor} = resource(owner, :post, "/floors", %{"name" => "Asks Floor"})
    [%{"id" => revision}] = resource(owner, :get, "/floors/#{floor}/revisions")
    [%{"id" => group}] = resource(owner, :get, "/revisions/#{revision}/groups")

    %{"id" => station} =
      resource(owner, :post, "/revisions/#{revision}/stations", %{
        "group_id" => group,
        "name" => "lead"
      })

    resource(owner, :patch, "/groups/#{group}", %{"root_station_id" => station})

    %{"id" => order, "root_item_id" => item} =
      resource(owner, :post, "/orders", %{
        "floor_id" => floor,
        "title" => "Release",
        "request" => "Prepare the release.",
        "budget_nano" => 1_000
      })

    runner =
      user
      |> runtime_fixture()
      |> runtime_resource(:post, "/items/#{item}/runner-token", %{"run" => 1})
      |> Map.fetch!("token")

    {:ok, scope} = CrossContext.authenticate_token(runner)
    {:ok, ask} = Work.post_ask(scope, item, %{"text" => "Which release?"})
    %{owner: owner, order: order, ask: to_string(ask.id)}
  end

  defp authorized(conn, token) do
    conn
    |> put_req_header("accept", "application/json")
    |> put_req_header("content-type", "application/json")
    |> put_req_header("authorization", "Bearer #{token}")
  end
end
