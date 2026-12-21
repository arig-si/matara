defmodule Matara.WorkbenchProviders.Calls do
  @moduledoc false

  alias Matara.WorkbenchProviders.Connections

  @default_timeout_ms 15_000
  @read_timeout_ms 5_000

  def call(id, command, opts) do
    timeout = Keyword.get(opts, :timeout, @default_timeout_ms)
    ask(id, &{:provider_call, &1, command, timeout}, timeout)
  end

  def read_offers(id), do: ask(id, &{:provider_offers, &1}, @read_timeout_ms)

  def notify(id, command) do
    case Connections.whereis(id) do
      nil ->
        {:error, :not_connected}

      pid ->
        send(pid, {:provider_notify, command})
        :ok
    end
  end

  defp ask(id, build_message, timeout) do
    case Connections.whereis(id) do
      nil -> {:error, :not_connected}
      pid -> ask_socket(pid, build_message, timeout)
    end
  end

  defp ask_socket(pid, build_message, timeout) do
    monitor = Process.monitor(pid)
    send(pid, build_message.({self(), monitor}))

    receive do
      {^monitor, reply} ->
        Process.demonitor(monitor, [:flush])
        reply

      {:DOWN, ^monitor, _, _, _} ->
        {:error, :not_connected}
    after
      timeout + 1_000 ->
        Process.demonitor(monitor, [:flush])
        {:error, :timeout}
    end
  end
end
