defmodule Matara.Execution.AcpLinksTest do
  use Matara.DataCase, async: true

  import Matara.ExecutionFixtures

  alias Matara.Execution.AcpLink
  alias Matara.Execution.AcpLinks
  alias Matara.Execution.RetransmissionBuffer
  alias Matara.Execution.Workbenches

  setup do
    ctx = setup_execution()
    id = work_item(ctx.provider)
    wb = Matara.Ids.new_workbench_id()

    {:ok, _} =
      Workbenches.insert(
        id: wb,
        work_item_id: TypeID.from_string!(id),
        provider_id: ctx.provider.id,
        offer: "general",
        state: :ready
      )

    Map.merge(ctx, %{wb: wb, item: id})
  end

  test "saving bumps the lock version and keeps the buffered lines", ctx do
    link = AcpLinks.insert(ctx.wb, ctx.item)
    assert %{lock_version: 1} = link

    saved = AcpLinks.save(%{link | sent: 2, turns: 1}, [{1, "a"}, {2, "b"}])

    assert %{lock_version: 2, sent: 2, turns: 1} = saved
    assert %{lock_version: 2, sent: 2} = AcpLinks.fetch(ctx.wb)
    assert [{1, "a"}, {2, "b"}] = RetransmissionBuffer.list(ctx.wb, 0)
    assert [{2, "b"}] = RetransmissionBuffer.list(ctx.wb, 1)
  end

  test "saving with a confirmation drops the confirmed lines in the same save", ctx do
    link = AcpLinks.insert(ctx.wb, ctx.item)
    link = AcpLinks.save(%{link | sent: 2}, [{1, "a"}, {2, "b"}])

    AcpLinks.save(%{link | sent: 3}, [{3, "c"}], 2)

    assert [{3, "c"}] = RetransmissionBuffer.list(ctx.wb, 0)
  end

  test "a stale copy cannot be saved", ctx do
    link = AcpLinks.insert(ctx.wb, ctx.item)
    AcpLinks.save(%{link | sent: 1}, [{1, "a"}])

    assert_raise Ecto.StaleEntryError, fn -> AcpLinks.save(%{link | sent: 5}, [{2, "b"}]) end

    assert %{sent: 1} = AcpLinks.fetch(ctx.wb)
    assert [{1, "a"}] = RetransmissionBuffer.list(ctx.wb, 0)
  end

  test "a missing row cannot be saved", ctx do
    link = AcpLinks.insert(ctx.wb, ctx.item)
    Repo.delete!(link)

    assert_raise Ecto.StaleEntryError, fn -> AcpLinks.save(link, []) end
  end

  test "keeps the client of the agent as it was", ctx do
    link = AcpLinks.insert(ctx.wb, ctx.item)

    client = %ACP2.Client{
      phase: :session_open,
      session_id: "s1",
      state: :running,
      capabilities: %ACP2.Capabilities{
        session: %ACP2.SessionCapabilities{mcp: %ACP2.McpCapabilities{acp: %{}}}
      },
      config_options: [
        %ACP2.ConfigOption{
          config_id: "model",
          name: "Model",
          type: :select,
          current_value: "m",
          options: [%ACP2.SelectOption{value: "m", name: "M"}]
        }
      ],
      pending_requests: [%ACP2.PendingRequest{id: 4, method: :prompt}],
      mcp_requests: [
        %ACP2.McpRequest{id: "tool-1", server_id: "matara", params: %{"name" => "work_item"}}
      ]
    }

    link = AcpLinks.save(%{link | client: client}, [])
    assert %{client: ^client} = AcpLinks.fetch(ctx.wb)

    AcpLinks.save(%{link | client: nil}, [])
    assert %{client: nil} = AcpLinks.fetch(ctx.wb)
  end

  test "a reset empties the buffer and keeps the lock current", ctx do
    link = AcpLinks.insert(ctx.wb, ctx.item)
    link = AcpLinks.save(%{link | sent: 1}, [{1, "a"}])

    reset = AcpLinks.reset(ctx.wb, %{link | sent: 0, client: nil})

    assert %{lock_version: 3, sent: 0} = reset
    assert [] = RetransmissionBuffer.list(ctx.wb, 0)
    assert %AcpLink{lock_version: 3} = AcpLinks.fetch(ctx.wb)
  end
end
