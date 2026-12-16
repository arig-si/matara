defmodule EventSourcing.AggregateSupervisor do
  @moduledoc false
  use Supervisor

  def start_link(store), do: Supervisor.start_link(__MODULE__, store)

  @impl true
  def init(store) do
    Supervisor.init(store.aggregate_registry().child_specs(store), strategy: :rest_for_one)
  end

  def lookup_or_start(store, stream_name, {module, opts}) do
    name = store.aggregate_registry().name(store, stream_name)

    case GenServer.whereis(name) do
      nil ->
        spec =
          Supervisor.child_spec({module, Keyword.put(opts, :name, name)}, restart: :temporary)

        start_child(store, stream_name, spec)

      pid ->
        {:ok, pid}
    end
  end

  defp start_child(store, stream_name, spec) do
    case store.aggregate_registry().start_child(store, stream_name, spec) do
      {:error, {:already_started, pid}} -> {:ok, pid}
      result -> result
    end
  end
end
