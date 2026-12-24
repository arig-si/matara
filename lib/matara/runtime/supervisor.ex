defmodule Matara.Runtime.Supervisor do
  @moduledoc false
  use Supervisor

  alias Matara.Environment
  alias Matara.EventStore
  alias Matara.Runtime.EventHandlers.ApprovalClosing

  def start_link(opts), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts), do: Supervisor.init(event_handlers(), strategy: :one_for_one)

  defp event_handlers do
    if Environment.sandbox?() or Environment.iex?(),
      do: [],
      else: [EventStore.subscriber_spec(ApprovalClosing.event_handler())]
  end
end
