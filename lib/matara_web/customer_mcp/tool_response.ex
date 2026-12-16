defmodule MataraWeb.CustomerMcp.ToolResponse do
  @moduledoc false

  alias Anubis.Server.Response
  alias MataraWeb.Rest.Errors

  def tool_response({:ok, payload}, frame), do: encode(payload, frame.context.protocol_version)

  def tool_response({:error, reason}, frame) do
    reason
    |> error_payload()
    |> encode(frame.context.protocol_version)
    |> Map.put(:isError, true)
  end

  defp encode(payload, "2025-03-26"), do: Response.json(Response.tool(), payload)
  defp encode(payload, _protocol), do: Response.structured(Response.tool(), payload)

  defp error_payload(reason) when reason in [:unauthenticated, :forbidden, :not_found, :conflict],
    do: %{code: reason, message: Errors.message(reason), fields: nil}

  defp error_payload({:forbidden, message}) when is_binary(message),
    do: %{code: :forbidden, message: message, fields: nil}

  defp error_payload({:rule, message}) when is_binary(message),
    do: %{code: :rule, message: message, fields: nil}

  defp error_payload(%Ecto.Changeset{} = changeset),
    do: %{
      code: :invalid_input,
      message: "Invalid input",
      fields: Errors.changeset_fields_with_paths(changeset)
    }

  defp error_payload(_reason),
    do: %{code: :internal_error, message: "Internal error", fields: nil}
end
