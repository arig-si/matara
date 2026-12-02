defmodule Matara.CustomerMcp.WaitSupervisor do
  @moduledoc false
  use Supervisor

  alias Matara.CustomerMcp.{WaitScanner, WaitWorker}

  def start_link(opts) do
    automatic = Keyword.get(opts, :automatic, true)
    server_opts = if automatic, do: [name: __MODULE__], else: []
    Supervisor.start_link(__MODULE__, automatic, server_opts)
  end

  @impl true
  def init(automatic) do
    Supervisor.init(
      [
        {DynamicSupervisor, strategy: :one_for_one},
        {WaitScanner, {self(), automatic}}
      ],
      strategy: :one_for_one
    )
  end

  def wake do
    if Process.whereis(__MODULE__), do: GenServer.cast(WaitScanner, :wake)
    :ok
  end

  def scan_once(supervisor, now), do: call(supervisor, {:claim, now})
  def purge_once(supervisor, now), do: call(supervisor, {:purge, now})
  def worker_pid(supervisor, id), do: call(supervisor, {:worker_pid, id})

  def recheck(supervisor, id, now) do
    case worker_pid(supervisor, id) do
      nil -> :ok
      pid -> WaitWorker.recheck(pid, now)
    end
  end

  def children(supervisor, module) do
    Enum.find_value(Supervisor.which_children(supervisor), fn
      {^module, pid, _, _} when is_pid(pid) -> pid
      _ -> nil
    end)
  end

  defp call(supervisor, message) do
    GenServer.call(children(supervisor, WaitScanner), message, :timer.seconds(30))
  end
end
