defmodule Matara.ExecutionEvents do
  @moduledoc false

  @events for {source, event} <- [
                worker: :state,
                worker: :cost_reported,
                worker: :turn_ended,
                worker: :workbench_destroyed,
                worker: :blocker_raised,
                dispatcher: :workbench_destroyed,
                dispatcher: :reconciled
              ],
              do: [:matara, :execution, source, event]

  def attach(options) do
    id = {__MODULE__, make_ref()}
    :telemetry.attach_many(id, @events, &__MODULE__.forward/4, {self(), options.supervisor})
    ExUnit.Callbacks.on_exit(fn -> :telemetry.detach(id) end)
  end

  def forward(
        [:matara, :execution, source, event],
        _measurements,
        %{tree: tree} = meta,
        {test, tree}
      ), do: send(test, {:execution, source, event, meta})

  def forward(_event, _measurements, _meta, _config), do: :ok

  def await_blocker(id, timeout \\ 5_000) do
    receive do
      {:execution, :worker, :blocker_raised, %{work_item_id: ^id} = meta} -> meta
    after
      timeout -> ExUnit.Assertions.flunk("no Blocker was raised on #{id}")
    end
  end

  def await_state(id, state, timeout \\ 5_000) do
    receive do
      {:execution, :worker, :state, %{work_item_id: ^id, state: ^state} = meta} -> meta
    after
      timeout -> ExUnit.Assertions.flunk("#{id} did not enter #{state}")
    end
  end

  def await_replacement(id, old, timeout \\ 5_000) do
    receive do
      {:execution, :worker, :state, %{work_item_id: ^id, pid: new}} when new != old -> new
    after
      timeout -> ExUnit.Assertions.flunk("#{id} was not replaced")
    end
  end

  def await_cost(id, nano, timeout \\ 5_000) do
    receive do
      {:execution, :worker, :cost_reported, %{work_item_id: ^id, reported_nano: ^nano}} -> :ok
    after
      timeout -> ExUnit.Assertions.flunk("#{id} did not report #{nano}")
    end
  end

  def await_turn_end(id, timeout \\ 5_000) do
    receive do
      {:execution, :worker, :turn_ended, %{work_item_id: ^id}} -> :ok
    after
      timeout -> ExUnit.Assertions.flunk("a Turn of #{id} did not end")
    end
  end

  def drain_states(id) do
    receive do
      {:execution, :worker, :state, %{work_item_id: ^id}} -> drain_states(id)
    after
      0 -> :ok
    end
  end

  def flush do
    receive do
      message when not (is_tuple(message) and elem(message, 0) == :execution) -> flush()
    after
      0 -> :ok
    end
  end
end
