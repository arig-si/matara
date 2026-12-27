defmodule MataraWeb.Rest.V1.ExtensionController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Schemas, only: [ref: 1]

  alias Matara.Extensions
  alias Matara.OpenApiSchema.ExtensionRegistrationResponse
  alias Matara.OpenApiSchema.ExtensionResponse
  alias Matara.OpenApiSchema.ExtensionStorageEntryResponse
  alias MataraWeb.OpenApiRender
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

  def set_enabled(conn, scope, _params) do
    extension = Extensions.get_extension!(scope, conn.path_params["identifier"])

    respond(
      conn,
      Extensions.set_enabled(scope, extension, conn.body_params),
      :ok,
      ExtensionResponse
    )
  end

  def delete(conn, scope, _params) do
    extension = Extensions.get_extension!(scope, conn.path_params["identifier"])

    respond(conn, Extensions.delete_extension(scope, extension), :ok, ExtensionResponse)
  end

  def storage(conn, scope, _params) do
    with {:ok, entries} <- Extensions.list_storage(scope, conn.path_params["identifier"]) do
      data = Enum.map(entries, &OpenApiRender.render(&1, ExtensionStorageEntryResponse))
      json(conn, %{data: data})
    end
  end

  def open_api_operation(:storage) do
    response =
      Schemas.object(%{data: Schemas.array(ref("ExtensionStorageEntry"))})

    operation =
      Operations.build(
        :list_extension_storage,
        [identifier_parameter()],
        response,
        200,
        nil
      )

    %{
      operation
      | description:
          "Owner only. Every key the Extension stored, ordered by key. A secret's value is never shown."
    }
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
          Schemas.object(request_fields([:title, :short_name, :websocket_url, :enabled]), [
            :title,
            :websocket_url
          ])
        )
      )

    %{
      operation
      | description:
          "Owner only. Every successful write replaces the prior key. Save the new key from this response."
    }
  end

  def open_api_operation(:set_enabled) do
    operation =
      Operations.build(
        :set_extension_enabled,
        [identifier_parameter()],
        Schemas.data_schema(ref("Extension")),
        200,
        Operations.request_body(Schemas.object(request_fields([:enabled])))
      )

    %{
      operation
      | description:
          "Owner only. Turns the Extension on or off. Its key, title and websocket_url stay as they are."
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

  defp request_fields(fields), do: Map.take(ExtensionResponse.schema().properties, fields)

  defp identifier_parameter,
    do: Operations.path_parameter(:identifier, ref("ExtensionIdentifier"), "Extension identifier")
end
