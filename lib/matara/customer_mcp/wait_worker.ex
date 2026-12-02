defmodule Matara.CustomerMcp.WaitWorker do
  @moduledoc false
  use GenServer, restart: :temporary

  alias Matara.CustomerMcp.Tasks

  @hint_delay_ms 50

  def start_link(args), do: GenServer.start_link(__MODULE__, args)

  def recheck(pid, now) do
    GenServer.call(pid, {:recheck, now}, :timer.seconds(15))
  catch
    :exit, {:noproc, _} -> :ok
    :exit, {:normal, _} -> :ok
  end

  @impl true
  def init({task, automatic}) do
    state = %{task: task, automatic: automatic, subscribed: false, timer: nil}
    if automatic, do: {:ok, state, {:continue, :recheck}}, else: {:ok, state}
  end

  @impl true
  def handle_continue(:recheck, state), do: check_and_wait(state, nil)

  @impl true
  def handle_call({:recheck, now}, _from, state) do
    case check_and_wait(state, now) do
      {:noreply, state} -> {:reply, :ok, state}
      {:stop, :normal, state} -> {:stop, :normal, :ok, state}
    end
  end

  @impl true
  def handle_info({:check, tag}, %{timer: {_, tag}} = state) do
    check_and_wait(%{state | timer: nil}, nil)
  end

  def handle_info({:wait_cancelled, id}, %{task: %{id: id}, automatic: true} = state) do
    check_and_wait(state, nil)
  end

  def handle_info({hint, id}, %{task: %{work_order_id: id}, automatic: true} = state)
      when hint in [:history_changed, :heartbeat_changed] do
    left = if state.timer, do: Process.read_timer(elem(state.timer, 0))

    if is_integer(left) and left > @hint_delay_ms,
      do: {:noreply, schedule(state, @hint_delay_ms)},
      else: {:noreply, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp check_and_wait(state, now) do
    state = ensure_subscribed(state)

    case Tasks.recheck(state.task, now) do
      {:ok, :stop} -> {:stop, :normal, state}
      {:ok, {:pending, delay}} -> {:noreply, schedule(state, delay)}
      {:error, :internal} -> {:noreply, schedule(state, Tasks.poll_interval_ms())}
    end
  end

  defp ensure_subscribed(%{subscribed: true} = state), do: state

  defp ensure_subscribed(state) do
    case Tasks.subscribe(state.task) do
      {:ok, _} -> %{state | subscribed: true}
      {:error, _} -> state
    end
  end

  defp schedule(%{automatic: false} = state, _delay), do: state

  defp schedule(state, delay) do
    if state.timer, do: Process.cancel_timer(elem(state.timer, 0))
    tag = make_ref()
    timer = Process.send_after(self(), {:check, tag}, delay)
    %{state | timer: {timer, tag}}
  end
end
