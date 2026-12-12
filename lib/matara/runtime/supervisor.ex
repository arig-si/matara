defmodule Matara.Runtime.Supervisor do
  @moduledoc false
  use Supervisor

  alias Matara.Environment
  alias Matara.EventStore.Subscriber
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
        {Subscriber, Subscribers.ApprovalClosing.subscriber()},
        {Subscriber, Subscribers.RaisedBlockers.subscriber()},
        {Subscriber, Subscribers.ClearedBlockers.subscriber()}
      ]
    end
  end
end
