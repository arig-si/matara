defmodule Matara.LlmWorkers.Supervisor do
  @moduledoc false
  use Supervisor

  alias Matara.Environment
  alias Matara.EventStore
  alias Matara.LlmWorkers.SessionListener
  alias Matara.LlmWorkers.WorkListener

  def start_link(opts), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts), do: Supervisor.init(listeners(), strategy: :one_for_one)

  defp listeners do
    if Environment.sandbox?() or Environment.iex?(),
      do: [],
      else: [
        EventStore.subscriber_spec(WorkListener.handler()),
        EventStore.subscriber_spec(SessionListener.handler())
      ]
  end
end
