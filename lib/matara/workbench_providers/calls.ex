defmodule Matara.WorkbenchProviders.Calls do
  @moduledoc false

  alias Matara.WorkbenchProviders.Connections

  @accept_timeout_ms 5_000

  def start(id, command) do
    case Connections.whereis(id) do
      nil -> {:error, :not_connected}
      pid -> request(pid, command)
    end
  end

  def await(ref, timeout) do
    receive do
      {^ref, reply} ->
        Process.demonitor(ref, [:flush])
        reply

      {:DOWN, ^ref, _, _, _} ->
        {:error, :not_connected}
    after
      timeout ->
        Process.demonitor(ref, [:flush])
        {:error, :no_answer}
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

  defp request(pid, command) do
    ref = Process.monitor(pid, alias: :demonitor)
    send(pid, {:provider_call, ref, command})

    receive do
      {^ref, :accepted} ->
        {:ok, ref}

      {^ref, {:rejected, reason}} ->
        Process.demonitor(ref, [:flush])
        {:error, reason}

      {:DOWN, ^ref, _, _, _} ->
        {:error, :not_connected}
    after
      @accept_timeout_ms ->
        Process.demonitor(ref, [:flush])
        {:error, :timeout}
    end
  end
end
