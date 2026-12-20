defmodule MataraWeb.Rest.V1.BlockerControllerTest do
  use MataraWeb.ConnCase, async: false

  import OpenApiSpex.TestAssertions

  alias Matara.EventStore
  alias Matara.Work
  alias Matara.Work.Projections
  alias Matara.WorkSubscribers

  setup :register_and_authorize_owner
  setup :raise_blocker

  describe "clear blocker" do
    test "renders the Blocker when data is valid", %{conn: conn, item: item, blocker: blocker} do
      conn =
        post(conn, ~p"/rest/v1/items/#{item}/blockers/#{blocker}/clear", %{"reason" => "Done."})

      assert %{"id" => ^blocker, "cleared_at" => cleared_at} = json_response(conn, 200)["data"]
      assert cleared_at
      assert_operation_response(conn, "clear_blocker")
    end

    test "renders errors when data is invalid", %{conn: conn, item: item, blocker: blocker} do
      conn = post(conn, ~p"/rest/v1/items/#{item}/blockers/#{blocker}/clear", %{"reason" => 1})
      assert json_response(conn, 422)["errors"] != %{}
    end
  end

  defp raise_blocker(%{scope: scope}) do
    order = work_order_fixture(scope)
    item = order.root_item_id
    id = to_string(Work.new_blocker_id())
    subscribers = WorkSubscribers.start()

    start_supervised!(
      EventStore.subscriber_spec(Projections.Blockers.projection(),
        callers: [self()],
        listen: false,
        poll_interval: :infinity
      )
    )

    {:ok, _, _version} =
      Work.raise_blocker(worker_scope(item), item, %{"id" => id, "reason" => "needs_access"})

    WorkSubscribers.settle(subscribers)

    %{item: item, blocker: id}
  end
end
