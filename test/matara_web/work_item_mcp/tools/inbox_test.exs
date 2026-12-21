defmodule MataraWeb.WorkItemMcp.Tools.InboxTest do
  use MataraWeb.WorkItemMcpCase, async: true

  alias MataraWeb.WorkItemMcp.Tools.Inbox

  setup do
    supplier_fixture()
  end

  test "reads the unread entries as text", ctx do
    assert {:ok, "Nothing new."} = call_tool(Inbox, ctx.supplier, %{})
  end

  test "answers unauthenticated for a scope without a token", ctx do
    assert {:error, %{"code" => "unauthenticated"}} =
             call_tool(Inbox, unauthenticated_scope(ctx), %{})
  end

  test "formats the messages and advances the cursor", ctx do
    subscribers = Matara.WorkSubscribers.all()
    {:ok, ask} = post_ask(ctx.supplier, ctx.item_id, %{"text" => "Which input?"})
    {:ok, _ask} = post_answer(ctx.customer, to_string(ask.id), %{"answer" => "The brief."})
    Matara.WorkSubscribers.run(subscribers)

    expected =
      "1 new, oldest first:\n\n1. Answer to your Ask #{ask.id}, from #{ctx.customer.user.email}:\nThe brief."

    assert {:ok, ^expected} = call_tool(Inbox, ctx.supplier, %{})
    assert {:ok, "Nothing new."} = call_tool(Inbox, ctx.supplier, %{})
  end
end
