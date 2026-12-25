defmodule MataraWeb.WorkItemMcp.ToolResponse do
  @moduledoc false

  alias Anubis.Server.Response

  @messages %{
    forbidden: "Forbidden",
    not_found: "Not found",
    conflict: "Conflict",
    timeout: "Not ready yet. Try again.",
    subscriber_not_running: "Not ready yet. Try again."
  }

  def reply(frame, fun),
    do: {:reply, tool_response(fun.(frame.assigns.current_scope), frame), frame}

  def tool_response({:ok, text}, _frame) when is_binary(text),
    do: Response.text(Response.tool(), text)

  def tool_response({:ok, payload}, frame), do: encode(payload, frame.context.protocol_version)

  def tool_response({:error, reason}, frame) do
    reason
    |> error_payload()
    |> encode(frame.context.protocol_version)
    |> Map.put(:isError, true)
  end

  defp encode(payload, "2025-03-26"), do: Response.json(Response.tool(), payload)
  defp encode(payload, _protocol), do: Response.structured(Response.tool(), payload)

  defp error_payload(reason) when is_map_key(@messages, reason),
    do: %{code: reason, message: @messages[reason], fields: nil}

  defp error_payload({:forbidden, message}) when is_binary(message),
    do: %{code: :forbidden, message: message, fields: nil}

  defp error_payload({:rule, message}) when is_binary(message),
    do: %{code: :rule, message: message, fields: nil}

  defp error_payload({:invalid_input, fields}),
    do: %{code: :invalid_input, message: "Invalid input", fields: fields}

  defp error_payload({:failed, message}) when is_binary(message),
    do: %{code: :failed, message: message, fields: nil}

  defp error_payload(%Ecto.Changeset{} = changeset),
    do: %{code: :invalid_input, message: "Invalid input", fields: fields(changeset)}

  defp error_payload(_reason),
    do: %{code: :internal_error, message: "Internal error", fields: nil}

  defp fields(changeset) do
    fields =
      Enum.group_by(
        changeset.errors,
        fn {field, {_message, opts}} -> opts[:path] || field end,
        fn {_field, {message, opts}} -> interpolate(message, opts) end
      )

    for {name, [%Ecto.Changeset{} | _] = children} <- changeset.changes,
        {child, index} <- Enum.with_index(children),
        {field, messages} <- fields(child),
        into: fields,
        do: {"#{name}[#{index}].#{field}", messages}
  end

  defp interpolate(message, opts) do
    Regex.replace(~r/%{(\w+)}/, message, fn _, key ->
      opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
    end)
  end
end
