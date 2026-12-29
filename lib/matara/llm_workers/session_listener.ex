defmodule Matara.LlmWorkers.SessionListener do
  @moduledoc "Has the sessions of LLM Workers read when Execution tells that something happened in one, and all of them when it starts. A session it could not read it reads again a little later."
  use GenServer

  alias Matara.Access.Scope
  alias Matara.Execution
  alias Matara.LlmWorkers.SessionReader

  require Logger

  @retry_ms to_timeout(second: 5)

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @impl true
  def init(opts) do
    Process.put(:"$callers", Keyword.get(opts, :callers, []))
    :ok = Execution.subscribe_harnesses(Scope.system())
    {:ok, MapSet.new(), {:continue, :read_all}}
  end

  @impl true
  def handle_continue(:read_all, retrying),
    do: {:noreply, Enum.reduce(SessionReader.unfinished(), retrying, &read/2)}

  @impl true
  def handle_info({:updated, harness}, retrying),
    do: {:noreply, read(to_string(harness.id), retrying)}

  def handle_info({:read, harness_id}, retrying),
    do: {:noreply, read(harness_id, MapSet.delete(retrying, harness_id))}

  defp read(harness_id, retrying) do
    case catch_up(harness_id) do
      :ok ->
        retrying

      {:error, reason} ->
        Logger.warning("Could not read the session of #{harness_id}: #{inspect(reason)}")
        retry(harness_id, retrying)
    end
  end

  defp catch_up(harness_id) do
    SessionReader.catch_up(harness_id)
  rescue
    error -> {:error, error}
  end

  defp retry(harness_id, retrying) do
    if harness_id not in retrying, do: Process.send_after(self(), {:read, harness_id}, @retry_ms)
    MapSet.put(retrying, harness_id)
  end
end
