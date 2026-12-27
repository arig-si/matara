defmodule Matara.ScriptedCaller do
  @moduledoc false
  use GenServer

  alias Matara.Execution
  alias Matara.Execution.Events.SessionOpened
  alias Matara.Execution.SessionEvents

  def child_spec({session_id, _test} = args),
    do: %{id: {__MODULE__, session_id}, start: {__MODULE__, :start_link, [args]}}

  def start_link(args), do: GenServer.start_link(__MODULE__, args)

  @impl true
  def init({session_id, test}) do
    Process.put(:"$callers", [test])
    SessionEvents.subscribe(session_id)
    {:ok, session_id}
  end

  @impl true
  def handle_info({:execution_session, id, %SessionOpened{restarted: restarted}}, id) do
    prompt(id, if(restarted, do: "You were restarted.", else: "Deliver"))
    {:noreply, id}
  end

  def handle_info(_other, id), do: {:noreply, id}

  defp prompt(id, text) do
    with {:ok, session} <- Execution.fetch_open_session(id),
         {:error, :stale} <- Execution.prompt_session(id, session.version, text) do
      Process.sleep(5)
      prompt(id, text)
    end
  end
end
