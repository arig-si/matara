defmodule EventSourcing.AggregateSupervisorTest do
  use ExUnit.Case, async: true

  alias EventSourcing.AggregateSupervisor
  alias EventSourcing.SubscriberSupervisor
  alias Matara.Repo

  defmodule Store do
    @moduledoc false
    use EventSourcing.EventStore, repo: Repo
  end

  defmodule OtherStore do
    @moduledoc false
    use EventSourcing.EventStore, repo: Repo
  end

  defmodule GlobalRegistry do
    @moduledoc false
    @behaviour EventSourcing.AggregateRegistry

    @impl true
    def child_specs(_store), do: [{DynamicSupervisor, name: __MODULE__, strategy: :one_for_one}]

    @impl true
    def name(store, stream_name), do: {:global, {store, stream_name}}

    @impl true
    def start_child(_store, _stream_name, spec),
      do: DynamicSupervisor.start_child(__MODULE__, spec)
  end

  defmodule GlobalStore do
    @moduledoc false
    use EventSourcing.EventStore, repo: Repo, aggregate_registry: GlobalRegistry
  end

  defmodule Counter do
    @moduledoc false
    use Agent

    def start_link(opts), do: Agent.start_link(fn -> 0 end, opts)
  end

  defp counter(store, stream),
    do: AggregateSupervisor.lookup_or_start(store, stream, {Counter, []})

  setup do
    start_supervised!(Store)
    :ok
  end

  test "concurrent callers share one process for a stream" do
    results =
      1..20
      |> Task.async_stream(fn _ -> counter(Store, "a") end)
      |> Enum.uniq()

    assert [{:ok, {:ok, pid}}] = results
    assert {:ok, ^pid} = counter(Store, "a")
  end

  test "streams and stores have independent processes" do
    start_supervised!(OtherStore)
    {:ok, pid} = counter(Store, "a")
    Agent.update(pid, &(&1 + 1))

    {:ok, other_stream} = counter(Store, "b")
    {:ok, other_store} = counter(OtherStore, "a")
    assert Agent.get(other_stream, & &1) == 0
    assert Agent.get(other_store, & &1) == 0
    assert Agent.get(pid, & &1) == 1
  end

  test "restarting subscriber notifications leaves aggregates running" do
    {:ok, pid} = counter(Store, "a")
    notifications = SubscriberSupervisor.notifications(Store)
    GenServer.stop(notifications)

    assert {:ok, ^pid} = counter(Store, "a")
  end

  test "a stopped process is replaced only on demand" do
    {:ok, pid} = counter(Store, "a")
    Agent.stop(pid)
    refute GenServer.whereis(Store.aggregate_registry().name(Store, "a"))

    assert {:ok, replacement} = counter(Store, "a")
    assert replacement != pid
  end

  test "the configured adapter chooses the supervisor and registered name" do
    start_supervised!(GlobalStore)
    assert {:ok, pid} = counter(GlobalStore, "a")
    assert [{:undefined, ^pid, :worker, _}] = DynamicSupervisor.which_children(GlobalRegistry)
    assert GenServer.whereis({:global, {GlobalStore, "a"}}) == pid
    assert {:ok, ^pid} = counter(GlobalStore, "a")
  end
end
