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
      if :global.whereis_name(name(id)) == self(), do: :global.unregister_name(name(id))
      :ok
    end)
  end

  def close(id, reason) do
    locked(id, fn ->
      with pid when is_pid(pid) <- :global.whereis_name(name(id)) do
        :global.unregister_name(name(id))
        send(pid, reason)
      end

      :ok
    end)
  end

  def connected?(id), do: is_pid(:global.whereis_name(name(id)))

  defp locked(id, fun), do: :global.trans({name(id), self()}, fun)
  defp name(id), do: {__MODULE__, id}
end
