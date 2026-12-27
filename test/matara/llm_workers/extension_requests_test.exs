defmodule Matara.LlmWorkers.ExtensionRequestsTest do
  use Matara.DataCase, async: true

  alias Matara.Ids
  alias Matara.LlmWorkers.ExtensionRequests
  alias Matara.WorkSubscribers

  setup :assigned_work_order

  defp get(work_item_id) do
    params = %{"workItemId" => work_item_id}
    ExtensionRequests.handle_request("com.example.a", "workItem/get", params)
  end

  test "says whether the Work Item has ended", ctx do
    assert get(ctx.root) == {:ok, %{ended: false}}

    cancel_work_item(ctx.member, ctx.root, %{})
    WorkSubscribers.run(ctx.subscribers)
    assert get(ctx.root) == {:ok, %{ended: true}}
  end

  test "does not know a Work Item that does not exist" do
    unknown = {:error, -32_014, "Unknown Work Item"}
    assert get(to_string(Ids.new_work_item_id())) == unknown
    assert get("nonsense") == unknown
    assert get(nil) == {:error, -32_602, "Invalid params"}
  end
end
