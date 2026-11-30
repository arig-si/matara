defmodule Matara.Work.HeartbeatClock do
  @moduledoc false
  use GenServer

  alias Matara.Work.Heartbeat

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil)

  @impl true
  def init(nil) do
    silence = Heartbeat.silent_after()
    Process.send_after(self(), :sweep, div(silence, 3))
    {:ok, div(silence, 12)}
  end

  @impl true
  def handle_info(:sweep, interval) do
    Heartbeat.sweep()
    Process.send_after(self(), :sweep, interval)
    {:noreply, interval}
  end
end
