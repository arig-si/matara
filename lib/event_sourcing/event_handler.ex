defmodule EventSourcing.EventHandler do
  @moduledoc "An at-least-once consumer of events from one partition."

  @enforce_keys [:name, :partition, :decode, :handle]
  defstruct @enforce_keys ++ [start_from: :origin, max_failures: :infinity]

  def handle(handler, event) do
    case handler.handle.(handler.decode.(event)) do
      :ok -> :ok
      {:ok, _result} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end
end
