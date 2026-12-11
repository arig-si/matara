defmodule MataraWeb.Rest.Operations do
  @moduledoc false
  import MataraWeb.Rest.Schemas,
    only: [array: 1, data_schema: 1, enum: 1, id: 0, nullable: 1, object: 1, ref: 1, work_id: 1]

  alias OpenApiSpex.Header
  alias OpenApiSpex.Operation
  alias OpenApiSpex.Schema

  @json "application/json"

  def read(name, resource, path) do
    build(name, path_parameters(path), data_schema(ref(resource)), 200, nil)
  end

  def page(name, resource, path, filters \\ []) do
    cursor = id()
    response = page_schema(ref(resource), cursor)
    parameters = path_parameters(path) ++ pagination_parameters(cursor) ++ filters
    build(name, parameters, response, 200, nil)
  end

  def page_schema(resource, cursor),
    do: object(%{data: array(resource), next_after: nullable(cursor)})

  def pagination_parameters(cursor) do
    [
      Operation.parameter(:after, :query, cursor, "Exclusive cursor"),
      Operation.parameter(
        :limit,
        :query,
        %Schema{type: :integer, minimum: 1, maximum: 100, default: 50},
        "Page size"
      )
    ]
  end

  def write(name, resource, path, schema, opts \\ []) do
    body = schema && request_body(schema)
    status = Keyword.get(opts, :status, 200)
    operation = build(name, path_parameters(path), data_schema(ref(resource)), status, body)

    %{
      operation
      | summary: Keyword.get(opts, :summary, operation.summary),
        description: opts[:description]
    }
  end

  def request_body(schema, description \\ "Request attributes", media_type \\ @json),
    do: Operation.request_body(description, media_type, schema, required: true)

  def json_response(description, schema), do: Operation.response(description, @json, schema)

  def path_parameters(path),
    do: Enum.map(path, &path_parameter(&1, resource_id(), "Resource identifier"))

  defp resource_id,
    do: %Schema{
      anyOf: [id(), work_id("wo"), work_id("wi"), work_id("ask"), work_id("blk")],
      description: "A UUID, or the prefixed id of a Work Order, Work Item, Ask or Blocker."
    }

  def path_parameter(name, schema, description),
    do: Operation.parameter(name, :path, schema, description, required: true)

  def build(name, parameters, schema, status, body) do
    description = if status == 201, do: "Created", else: "OK"
    response = json_response(description, schema)
    build_operation(name, parameters, status, response, body)
  end

  def build_operation(name, parameters, status, response, body \\ nil, descriptions \\ %{}) do
    responses = %{
      status => response,
      400 => error("Malformed request"),
      401 =>
        Operation.response(
          Map.get(descriptions, 401, "Missing or invalid bearer credential"),
          @json,
          ref("Error"),
          headers: %{"WWW-Authenticate" => %Header{schema: enum(["Bearer"])}}
        ),
      403 => error(Map.get(descriptions, 403, "Operation forbidden for this principal")),
      404 =>
        error(Map.get(descriptions, 404, "Resource absent or outside this principal's scope")),
      406 => error("Only application/json is available"),
      409 => error(Map.get(descriptions, 409, "Operation conflicts with current state")),
      413 => error("Request body too large"),
      422 => json_response("Invalid request fields", ref("ValidationError"))
    }

    %Operation{
      operationId: Atom.to_string(name),
      summary: Phoenix.Naming.humanize(name),
      parameters: parameters,
      requestBody: body,
      responses: responses
    }
  end

  defp error(description), do: json_response(description, ref("Error"))
end
