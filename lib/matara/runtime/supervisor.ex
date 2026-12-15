defmodule Matara.Runtime.Supervisor do
  @moduledoc false
  use Supervisor

  alias Matara.Environment
  alias Matara.EventStore
  alias Matara.Runtime.Subscribers

  def start_link(opts), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    children = [Matara.Runtime.Partition] ++ watch() ++ subscribers()
    Supervisor.init(children, strategy: :one_for_one)
  end

  defp watch do
    if Environment.sandbox?(), do: [], else: [Matara.Runtime.Watch]
  end

  defp subscribers do
    if Environment.sandbox?() or Environment.iex?() do
      []
    else
      [
        EventStore.subscriber_spec(Subscribers.ApprovalClosing.subscriber()),
        EventStore.subscriber_spec(Subscribers.RaisedBlockers.subscriber()),
        EventStore.subscriber_spec(Subscribers.ClearedBlockers.subscriber())
      ]
    end
  end
end
