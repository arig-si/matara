defmodule Matara.ExecutionEvents do
  @moduledoc false

  import ExUnit.Assertions

  alias Matara.Execution.Events.CostReported
  alias Matara.Execution.Events.SessionClosed
  alias Matara.Execution.Events.SessionIdle

  def await_failure(id, timeout \\ 5_000) do
    receive do
      {:execution_session, ^id, %SessionClosed{failure_reason: reason}} when is_binary(reason) ->
        reason
    after
      timeout -> flunk("#{id} was not closed with a failure")
    end
  end

  def await_idle(id, timeout \\ 5_000) do
    receive do
      {:execution_session, ^id, %SessionIdle{} = idle} -> idle
    after
      timeout -> flunk("#{id} did not become idle")
    end
  end

  def await_cost(id, nano, timeout \\ 5_000) do
    receive do
      {:execution_session, ^id, %CostReported{amount_nano: ^nano}} -> :ok
    after
      timeout -> flunk("#{id} did not report #{nano}")
    end
  end

  def await_rejoined(id, timeout \\ 5_000) do
    receive do
      {:execution_session, ^id, :rejoined} -> :ok
    after
      timeout -> flunk("#{id} was not rejoined")
    end
  end

  def await_replacement(id, timeout \\ 5_000) do
    receive do
      {:execution_session, ^id, {:server_started, _}} -> :ok
    after
      timeout -> flunk("#{id} got no new server")
    end
  end

  def drain(id) do
    receive do
      {:execution_session, ^id, _event} -> drain(id)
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
      when not (is_tuple(message) and elem(message, 0) in [:execution_session, :telemetry]) ->
        flush()
    after
      0 -> :ok
    end
  end
end
