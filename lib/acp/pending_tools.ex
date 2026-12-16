defmodule ACP.PendingTools do
  @moduledoc "Tool details reported separately from their permission requests within a Turn."

  def track(calls, %{"toolCallId" => id, "status" => status})
      when status in ["completed", "failed"], do: Map.delete(calls, id)

  def track(calls, %{"toolCallId" => id} = update) when is_binary(id) and byte_size(id) <= 256 do
    details = Map.take(update, ~w(title name kind rawInput))

    if (map_size(calls) < 32 or is_map_key(calls, id)) and
         byte_size(JSON.encode!(details)) <= 65_536 do
      Map.update(calls, id, details, &Map.merge(&1, details))
    else
      Map.delete(calls, id)
    end
  end

  def track(calls, _), do: calls

  def enrich(%{"toolCall" => %{"toolCallId" => id} = tool} = params, calls),
    do: %{params | "toolCall" => Map.merge(Map.get(calls, id, %{}), tool)}

  def enrich(params, _), do: params
end
