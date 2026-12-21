defmodule Matara.Execution.NoAnswerTest do
  use Matara.DataCase, async: false

  import Matara.ExecutionFixtures

  alias Matara.Execution

  setup do
    setup_execution(timings: [create: 50, destroy: 50, start_agent: 50])
  end

  defp await(fun, tries \\ 150) do
    cond do
      fun.() -> :ok
      tries == 0 -> flunk("the condition did not hold")
      true -> Process.sleep(20) && await(fun, tries - 1)
    end
  end

  test "a provider silent on workbench/create is asked three times, then the Work Item is blocked",
       ctx do
    id = work_item(ctx.provider)

    {_agent, _provider} =
      start_agent(ctx, script: %{"workbench/create" => :no_answer})

    Execution.ensure_work_item(id, ctx.options)

    for _ <- 1..3, do: assert_receive({:from_matara, "workbench/create", _}, 2_000)
    await(fn -> match?([%{reason: "workbench_failed"}], blockers(ctx, id)) end)
  end

  test "a provider silent on agent/start is asked three times, then the Work Item is blocked",
       ctx do
    id = work_item(ctx.provider)
    {_agent, provider} = start_agent(ctx, script: %{"agent/start" => :no_answer})
    Execution.ensure_work_item(id, ctx.options)
    make_ready(ctx, provider)

    for _ <- 1..3, do: assert_receive({:from_matara, "agent/start", _}, 2_000)
    await(fn -> match?([%{reason: "agent_start_failed"}], blockers(ctx, id)) end)
  end
end
