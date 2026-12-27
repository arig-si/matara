defmodule Matara.LlmWorkers.WorkListenerTest do
  use Matara.DataCase, async: true

  import Matara.LlmWorkersFixtures

  alias Matara.Execution

  setup :assigned_work_order

  test "a Work Item that ended before it was heard of gets no session", ctx do
    {:ok, _, _} = cancel_work_item(ctx.member, ctx.root, %{})
    hear_work()

    assert %{state: :ended, session_id: session_id} = llm_worker(ctx.root)
    assert {:error, :not_found} = Execution.fetch_open_session(session_id)
  end
end
