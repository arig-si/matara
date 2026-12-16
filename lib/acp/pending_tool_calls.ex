defmodule ACP.PendingToolCalls do
  @moduledoc "Tool call updates awaiting a permission request during a prompt turn."

  def update(tool_calls, %{"toolCallId" => tool_call_id, "status" => status})
      when status in ["completed", "failed"], do: Map.delete(tool_calls, tool_call_id)

  def update(tool_calls, %{"toolCallId" => tool_call_id} = tool_call_update)
      when is_binary(tool_call_id) and byte_size(tool_call_id) <= 256 do
    tool_call_fields = Map.take(tool_call_update, ~w(title name kind rawInput))

    if (map_size(tool_calls) < 32 or is_map_key(tool_calls, tool_call_id)) and
         byte_size(JSON.encode!(tool_call_fields)) <= 65_536 do
      Map.update(tool_calls, tool_call_id, tool_call_fields, &Map.merge(&1, tool_call_fields))
    else
      Map.delete(tool_calls, tool_call_id)
    end
  end

  def update(tool_calls, _), do: tool_calls

  def enrich_permission_request(
        %{"toolCall" => %{"toolCallId" => tool_call_id} = tool_call} = permission_request,
        tool_calls
      ),
      do: %{
        permission_request
        | "toolCall" => Map.merge(Map.get(tool_calls, tool_call_id, %{}), tool_call)
      }

  def enrich_permission_request(permission_request, _), do: permission_request
end
