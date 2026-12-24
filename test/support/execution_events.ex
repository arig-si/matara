defmodule Matara.ExecutionEvents do
  @moduledoc false

  import ExUnit.Assertions

  def await_blocker(id, timeout \\ limit()) do
    receive do
      {:execution_work_item, ^id, {:blocker_raised, reason}} -> reason
    after
      timeout -> flunk("no Blocker was raised on #{id}")
    end
  end

  def await_turn_end(id, timeout \\ limit()) do
    receive do
      {:execution_work_item, ^id, {:turn_ended, outcome}} -> outcome
    after
      timeout -> flunk("a Turn of #{id} did not end")
    end
  end

  def await_cost(id, nano, timeout \\ limit()) do
    receive do
      {:execution_work_item, ^id, {:cost_reported, ^nano}} -> :ok
    after
      timeout -> flunk("#{id} did not report #{nano}")
    end
  end

  def await_rejoined(id, timeout \\ limit()) do
    receive do
      {:execution_work_item, ^id, :agent_rejoined} -> :ok
    after
      timeout -> flunk("the agent of #{id} did not rejoin")
    end
  end

  def await_replacement(id, timeout \\ limit()) do
    receive do
      {:execution_work_item, ^id, {:worker_started, _}} -> :ok
    after
      timeout -> flunk("#{id} got no new worker")
    end
  end

  def eventually(fun), do: poll(fun, System.monotonic_time(:millisecond) + limit())

  def limit, do: Application.fetch_env!(:ex_unit, :assert_receive_timeout)

  defp poll(fun, deadline) do
    cond do
      fun.() ->
        :ok

      System.monotonic_time(:millisecond) > deadline ->
        flunk("the condition did not hold")

      true ->
        Process.sleep(20)
        poll(fun, deadline)
    end
  end

  def drain(id) do
    receive do
      {:execution_work_item, ^id, _event} -> drain(id)
    after
      0 -> :ok
    end
  end

  def watch(event, filter) do
    id = {__MODULE__, make_ref()}

    :telemetry.attach(
      id,
      [:matara, :execution | event],
      &__MODULE__.forward/4,
      {self(), event, filter}
    )

    ExUnit.Callbacks.on_exit(fn -> :telemetry.detach(id) end)
  end

  def forward(_name, measurements, meta, {test, event, filter}) do
    if Enum.all?(filter, fn {key, value} -> Map.get(meta, key) == value end),
      do: send(test, {:telemetry, event, measurements, meta})
  end

  def flush do
    receive do
      message
      when not (is_tuple(message) and elem(message, 0) in [:execution_work_item, :telemetry]) ->
        flush()
    after
      0 -> :ok
    end
  end
end
