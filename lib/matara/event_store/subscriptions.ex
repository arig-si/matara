defmodule Matara.EventStore.Subscriptions do
  @moduledoc false
  alias Matara.EventStore.SubscriptionServer

  @registry Matara.EventStore.Registry
  @supervisor Matara.EventStore.SubscriptionSupervisor

  def registry, do: @registry
  def supervisor, do: @supervisor

  def subscribe(subscription_name, partition_id, opts \\ [])
      when is_binary(subscription_name) and is_integer(partition_id) do
    opts = Keyword.put_new(opts, :subscriber, self())

    case DynamicSupervisor.start_child(
           @supervisor,
           {SubscriptionServer, {subscription_name, partition_id, opts}}
         ) do
      {:ok, pid} -> {:ok, pid}
      {:error, {:already_started, _pid}} -> {:error, :subscription_already_exists}
      {:error, reason} -> {:error, reason}
    end
  end

  def ack(subscription_name, partition_id, version) when is_integer(version) do
    case Registry.lookup(@registry, {partition_id, subscription_name}) do
      [{pid, _}] -> GenServer.call(pid, {:ack, version})
      [] -> {:error, :subscription_not_found}
    end
  end
end
