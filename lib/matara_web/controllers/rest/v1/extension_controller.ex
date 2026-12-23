defmodule MataraWeb.Rest.V1.ExtensionController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Schemas, only: [ref: 1]

  alias Matara.Extensions
  alias Matara.OpenApiSchema.ExtensionRegistrationResponse
  alias Matara.OpenApiSchema.ExtensionResponse
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas
  alias OpenApiSpex.Header
  alias OpenApiSpex.Operation

  plug :require_json_object

  def index(conn, scope, params),
    do: respond(conn, Extensions.list(scope, page_params(params)), :ok, ExtensionResponse)

  def update(conn, scope, _params),
    do:
      respond(
        conn,
        Extensions.register(scope, conn.path_params["identifier"], conn.body_params),
        :ok,
        ExtensionRegistrationResponse
      )

  def delete(conn, scope, _params) do
    extension = Extensions.get_extension!(scope, conn.path_params["identifier"])

    respond(conn, Extensions.delete_extension(scope, extension), :ok, ExtensionResponse)
  end

  def open_api_operation(:index) do
    params = Operations.pagination_parameters(ref("ExtensionIdentifier"))

    %{
      Operations.build(
        :list_extensions,
        params,
        Operations.page_schema(
          ref("Extension"),
          ExtensionResponse.schema().properties.identifier
        ),
        200,
        nil
      )
      | description: "Owner only. Ordered by ascending ASCII identifier."
    }
  end

  def open_api_operation(:update) do
    response =
      Operation.response(
        "Registered or replaced",
        "application/json",
        Schemas.data_schema(ref("ExtensionRegistration")),
        headers: %{
          "Cache-Control" => %Header{required: true, schema: Schemas.enum(["no-store"])}
        }
      )

    operation =
      Operations.build_operation(
        :register_extension,
        [identifier_parameter()],
        200,
        response,
        Operations.request_body(
          Schemas.object(Map.take(ExtensionResponse.schema().properties, [:websocket_url]))
        )
      )

    %{
      operation
      | description:
          "Owner only. Every successful write replaces the prior key. Save the new key from this response."
    }
  end

  def open_api_operation(:delete) do
    operation =
      Operations.build(
        :delete_extension,
        [identifier_parameter()],
        Schemas.data_schema(ref("Extension")),
        200,
        nil
      )

    %{operation | description: "Owner only. Returns metadata for the registration removed."}
  end

  defp identifier_parameter,
    do: Operations.path_parameter(:identifier, ref("ExtensionIdentifier"), "Extension identifier")
end
