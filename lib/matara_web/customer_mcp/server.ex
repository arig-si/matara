defmodule MataraWeb.CustomerMcp.Server do
  @moduledoc false

  use Anubis.Server,
    name: "matara-customer",
    version: "0.3.0",
    capabilities: [:tools],
    protocol_versions: ~w(2025-03-26 2025-06-18 2025-11-25 2026-07-28)

  alias Anubis.Server.Component.Tool
  alias Anubis.Server.Response
  alias Matara.Access.Scope
  alias Matara.CrossContext
  alias Matara.Input
  alias MataraWeb.CustomerMcp.Tools
  alias MataraWeb.Rest.Errors

  @impl Anubis.Server
  def server_tools(_tools, _frame) do
    Enum.map(Tools.definitions(), fn definition ->
      %Tool{
        name: definition.name,
        description: definition.description,
        input_schema: definition.inputSchema,
        validate_input: &{:ok, &1}
      }
    end)
  end

  @impl Anubis.Server
  def handle_tool_call(name, args, frame) do
    result =
      try do
        with {:ok, scope} <- request_scope(frame.context.headers) do
          Tools.call(scope, name, args)
        end
      rescue
        Ecto.NoResultsError -> {:error, :not_found}
        Bodyguard.NotAuthorizedError -> {:error, :forbidden}
      end

    {:reply, tool_response(result, frame.context.protocol_version), frame}
  end

  defp request_scope(%{
         "matara-mcp-credential" => <<user_id::binary-size(36), ":", token_id::binary-size(36)>>
       }) do
    with {:ok, user_id} <- Input.parse_uuid(user_id),
         {:ok, token_id} <- Input.parse_uuid(token_id),
         {:ok, scope} <-
           CrossContext.refresh_scope(%Scope{
             kind: :user,
             subject_id: user_id,
             token_id: token_id
           }) do
      {:ok, scope}
    else
      _ -> {:error, :unauthenticated}
    end
  end

  defp request_scope(_headers), do: {:error, :unauthenticated}

  defp tool_response({:ok, payload}, protocol), do: encode(payload, protocol)

  defp tool_response({:error, reason}, protocol) do
    reason |> error_payload() |> encode(protocol) |> Map.put(:isError, true)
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
