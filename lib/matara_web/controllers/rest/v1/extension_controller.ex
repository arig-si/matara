defmodule MataraWeb.Rest.V1.ExtensionController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Schemas, only: [ref: 1]

  alias Matara.Extensions
  alias MataraWeb.Rest.{Operations, Schemas}
  alias OpenApiSpex.{Header, Operation}

  plug :require_json_object

  def index(conn, scope, params),
    do: respond(conn, Extensions.list(scope, page_params(params)))

  def update(conn, scope, _params),
    do:
      respond(conn, Extensions.register(scope, conn.path_params["identifier"], conn.body_params))

  def delete(conn, scope, _params) do
    extension = Extensions.get_extension!(scope, conn.path_params["identifier"])

    with {:ok, extension} <- Extensions.delete_extension(scope, extension),
         do: render(conn, :show, extension: extension)
  end

  def open_api_operation(:index) do
    params = Operations.pagination_parameters(ref("ExtensionIdentifier"))

    %{
      Operations.build(:list_extensions, params, ref("ExtensionPage"), 200, nil)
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
        Operations.request_body(ref("RegisterExtension"))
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
    do:
      Operations.path_parameter(
        :identifier,
        ref("ExtensionIdentifier"),
        "Extension identifier"
      )
end
