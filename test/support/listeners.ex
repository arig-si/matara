defmodule Matara.Listeners do
  @moduledoc "Runs every subscriber of Work and Execution over and over, as the application does outside a sandbox."
  use GenServer

  alias Matara.EventStore
  alias Matara.LlmWorkers.SessionListener
  alias Matara.LlmWorkers.WorkListener
  alias Matara.WorkSubscribers

  @every 10

  def start_link(callers), do: GenServer.start_link(__MODULE__, callers)

  def all, do: WorkSubscribers.all() ++ [WorkListener.handler(), SessionListener.handler()]

  @impl true
  def init(callers) do
    Process.flag(:trap_exit, true)
    Process.put(:"$callers", callers)
    {:ok, all(), 0}
  end

  @impl true
  def handle_info(:timeout, subscribers) do
    for subscriber <- subscribers, do: EventStore.run_in_sandbox(subscriber)
    {:noreply, subscribers, @every}
  end

  def handle_info(_other, subscribers), do: {:noreply, subscribers, @every}
end
