defmodule Matara.WorkbenchProviders.Connections do
  @moduledoc false

  def register(id) do
    locked(id, fn ->
      previous = :global.whereis_name(name(id))
      :yes = :global.re_register_name(name(id), self())
      if is_pid(previous) and previous != self(), do: send(previous, :connection_replaced)
      :ok
    end)
  end

  def unregister(id) do
    locked(id, fn ->
      if :global.whereis_name(name(id)) == self() do
        :global.unregister_name(name(id))
        :unregistered
      else
        :not_registered
      end
    end)
  end

  def connected?(id), do: is_pid(whereis(id))

  def whereis(id) do
    case :global.whereis_name(name(id)) do
      :undefined -> nil
      pid -> pid
    end
  end

  def all do
    for {{__MODULE__, id}, pid} <- registered(), into: %{}, do: {id, pid}
  end

  defp registered do
    for name <- :global.registered_names(),
        match?({__MODULE__, _}, name),
        pid = :global.whereis_name(name),
        is_pid(pid),
        do: {name, pid}
  end

  defp locked(id, fun), do: :global.trans({name(id), self()}, fun)
  defp name(id), do: {__MODULE__, id}
end
