defmodule Matara.Work.Supervisor do
  @moduledoc false
  use Supervisor

  alias Matara.Environment
  alias Matara.EventStore.Subscriber
  alias Matara.Work.Projections

  def start_link(opts), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    children = [Matara.Work.Partition] ++ watch() ++ subscribers()
    Supervisor.init(children, strategy: :one_for_one)
  end

  defp watch do
    if Environment.sandbox?(), do: [], else: [Matara.Work.RunnerWatch]
  end

  defp subscribers do
    if Environment.sandbox?() or Environment.iex?() do
      []
    else
      [
        {Subscriber, Projections.Inbox.projection()},
        {Subscriber, Projections.Wanted.projection()},
        {Subscriber, Projections.History.projection()},
        {Subscriber, Projections.ApprovalClosing.projection()},
        {Subscriber, Projections.RunnerBlockers.projection()}
      ]
    end
  end
end
