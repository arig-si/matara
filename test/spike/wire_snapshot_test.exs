defmodule MataraWeb.Spike.WireSnapshotTest do
  use MataraWeb.ConnCase, async: false

  alias Matara.AcceptanceFixtures
  alias MataraWeb.CustomerMcp.Tools.GetWorkOrder

  @moduletag :spike

  test "writes the wire of the six cases" do
    {user, token} = AcceptanceFixtures.owner_fixture()
    scope = Matara.Accounts.scope_for_user(user)
    order = work_order_fixture(scope)
    item = order.root_item_id
    approval_request_fixture(item)

    {:ok, _, _} =
      Matara.Work.raise_blocker(Matara.Access.Scope.system(), item, %{"reason" => "budget"})

    runtime = AcceptanceFixtures.runtime_fixture(user)
    runner = AcceptanceFixtures.runner_token_fixture(runtime, item)
    rest = authorize(build_conn(), token)

    get_json = fn conn, path -> conn |> get(path) |> json_response(200) end
    approval_requests = get_json.(rest, "/rest/v1/approval-requests")
    [%{"id" => approval_request} | _] = approval_requests["data"]
    frame = %{assigns: %{current_scope: scope}, context: %{protocol_version: "2025-06-18"}}

    {:reply, %{structured_content: mcp_order}, _frame} =
      GetWorkOrder.execute(%{work_order_id: order.id}, frame)

    snapshot = %{
      "rest list_orders" => get_json.(rest, "/rest/v1/orders"),
      "rest get_order" => get_json.(rest, "/rest/v1/orders/#{order.id}"),
      "rest list_items" => get_json.(rest, "/rest/v1/orders/#{order.id}/items"),
      "rest get_item" => get_json.(rest, "/rest/v1/items/#{item}"),
      "rest list_approval_requests" => approval_requests,
      "rest get_approval_request" =>
        get_json.(rest, "/rest/v1/approval-requests/#{approval_request}"),
      "runtime runner_work_item" =>
        get_json.(authorize(build_conn(), runner), "/runtime/v1/runner/work-item"),
      "runtime get_approval_request" =>
        get_json.(
          authorize(build_conn(), runner),
          "/runtime/v1/runner/approval-requests/#{approval_request}?run=1"
        ),
      "customer_mcp get_work_order" => mcp_order |> JSON.encode!() |> JSON.decode!()
    }

    File.write!(
      System.fetch_env!("SNAPSHOT_OUT"),
      snapshot |> normalize() |> Jason.encode!(pretty: true)
    )
  end

  defp normalize(map) when is_map(map),
    do:
      map
      |> Enum.sort()
      |> Jason.OrderedObject.new()
      |> then(&%{&1 | values: Enum.map(&1.values, fn {k, v} -> {k, normalize(v)} end)})

  defp normalize(list) when is_list(list), do: Enum.map(list, &normalize/1)

  defp normalize(value) when is_binary(value) do
    cond do
      value =~ ~r/^[a-z]+_[0-7][0-9a-z]{25}$/ -> "<" <> hd(String.split(value, "_")) <> "_id>"
      value =~ ~r/^[0-9a-f]{8}-[0-9a-f]{4}-/ -> "<uuid>"
      value =~ ~r/^\d{4}-\d\d-\d\dT/ -> "<time>"
      true -> value
    end
  end

  defp normalize(value), do: value
end
