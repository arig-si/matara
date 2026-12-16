defmodule Matara.Runtime.Supervisor do
  @moduledoc false
  use Supervisor

  alias Matara.Environment
  alias Matara.EventStore
  alias Matara.Runtime.EventHandlers

  def start_link(opts), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    children = [Matara.Runtime.Partition] ++ watch() ++ event_handlers()
    Supervisor.init(children, strategy: :one_for_one)
  end

  defp watch do
    if Environment.sandbox?(), do: [], else: [Matara.Runtime.Watch]
  end

  defp event_handlers do
    if Environment.sandbox?() or Environment.iex?() do
      []
    else
      [
        EventStore.subscriber_spec(EventHandlers.ApprovalClosing.event_handler()),
        EventStore.subscriber_spec(EventHandlers.RaisedBlockers.event_handler()),
        EventStore.subscriber_spec(EventHandlers.ClearedBlockers.event_handler())
      ]
    end
  end
end
