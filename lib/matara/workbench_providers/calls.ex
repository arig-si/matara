defmodule Matara.WorkbenchProviders.Calls do
  @moduledoc false

  alias Matara.WorkbenchProviders.Connections

  @default_timeout_ms 15_000
  @max_timeout_ms 300_000

  def call(id, command, opts) do
    timeout = timeout(Keyword.get(opts, :timeout))

    case Connections.whereis(id) do
      nil -> {:error, :not_connected}
      pid -> ask(pid, command, timeout)
    end
  end

  def start(id, command, opts) do
    timeout = timeout(Keyword.get(opts, :timeout))

    case Connections.whereis(id) do
      nil ->
        {:error, :not_connected}

      pid ->
        ref = Process.monitor(pid, alias: :demonitor)
        send(pid, {:provider_call, ref, command, timeout})
        {:ok, ref}
    end
  end

  def notify(id, command) do
    case Connections.whereis(id) do
      nil ->
        {:error, :not_connected}

      pid ->
        send(pid, {:provider_notify, command})
        :ok
    end
  end

  defp timeout(timeout) when is_integer(timeout) and timeout > 0,
    do: min(timeout, @max_timeout_ms)

  defp timeout(_), do: @default_timeout_ms

  defp ask(pid, command, timeout) do
    ref = Process.monitor(pid, alias: :demonitor)
    send(pid, {:provider_call, ref, command, timeout})

    receive do
      {^ref, reply} ->
        Process.demonitor(ref, [:flush])
        reply

      {:DOWN, ^ref, _, _, _} ->
        {:error, :not_connected}
    after
      timeout + 1_000 ->
        Process.demonitor(ref, [:flush])
        {:error, :timeout}
    end
  end
end
