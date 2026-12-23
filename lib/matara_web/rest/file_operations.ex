defmodule MataraWeb.Rest.FileOperations do
  @moduledoc false

  import MataraWeb.Rest.Schemas,
    only: [data_schema: 1, id: 0, object: 1, text: 0]

  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas
  alias OpenApiSpex.Header
  alias OpenApiSpex.Operation
  alias OpenApiSpex.Schema

  @error_descriptions %{
    401 => "Authentication required",
    403 => "Forbidden",
    404 => "Not found",
    409 => "Conflict"
  }

  def floor_id, do: Operations.path_parameter(:id, Schemas.floor_id(), "Floor ID")
  def revision_id, do: Operations.path_parameter(:id, Schemas.revision_id(), "Revision ID")

  def page(action, parameters, metadata, cursor) do
    response = Operations.json_response("OK", Operations.page_schema(metadata, cursor))
    build(action, parameters ++ Operations.pagination_parameters(cursor), 200, response)
  end

  def upload(action, parameters, metadata, properties) do
    body = Operations.request_body(object(properties), "Upload", "multipart/form-data")
    response = Operations.json_response("Created", data_schema(metadata))
    build(action, parameters, 201, response, body)
  end

  def download(action, parameters, media_type \\ "*/*") do
    headers = %{
      "Content-Disposition" => %Header{schema: text()},
      "Content-Length" => %Header{schema: %Schema{type: :integer}},
      "ETag" => %Header{schema: text()}
    }

    response = Operation.response("File bytes", media_type, binary(), headers: headers)
    build(action, parameters, 200, response)
  end

  def build(action, parameters, status, response, body \\ nil) do
    Operations.build_operation(action, parameters, status, response, body, @error_descriptions)
  end

  def file do
    object(%{
      id: id(),
      sha256: digest(),
      media_type: %Schema{type: :string, default: "application/octet-stream"},
      size: %Schema{type: :integer, minimum: 0, maximum: 104_857_600}
    })
  end

  def skill, do: object(%{id: id(), name: key(), file_sha256: digest()})
  def digest, do: %Schema{type: :string, pattern: "^[a-f0-9]{64}$"}
  def key, do: %Schema{type: :string, pattern: "^[a-z][a-z0-9-]{0,63}$"}
  def binary, do: %Schema{type: :string, format: :binary}
end
