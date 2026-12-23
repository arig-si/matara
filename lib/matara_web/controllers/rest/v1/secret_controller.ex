defmodule MataraWeb.Rest.V1.SecretController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Schemas, only: [key: 0, ref: 1]

  alias Matara.Floors
  alias Matara.OpenApiSchema.FloorSecretResponse
  alias MataraWeb.Rest.Errors
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas

  plug :require_json_object when action != :update

  def index(conn, scope, %{id: id} = params),
    do:
      respond(conn, Floors.list_secrets(scope, id, page_params(params)), :ok, FloorSecretResponse)

  def update(conn, scope, %{id: id}) do
    # Refused before the body, which holds the secret, is read.
    with :ok <- Bodyguard.permit(Floors, :write_secret, scope),
         do: update_secret(conn, scope, id)
  end

  def delete(conn, scope, %{id: id}) do
    secret = Floors.get_secret!(scope, id, conn.path_params["name"])

    with {:ok, secret} <- Floors.delete_secret(scope, secret),
         do: respond(conn, {:ok, secret}, :ok, FloorSecretResponse)
  end

  defp update_secret(conn, scope, id) do
    with [header | _] <- get_req_header(conn, "content-type"),
         {:ok, "application", "json", _params} <- Plug.Conn.Utils.content_type(header) do
      case read_body(conn) do
        {:ok, body, conn} -> write_secret(conn, scope, id, body)
        {:more, _body, conn} -> Errors.request_too_large(conn)
        {:error, _reason} -> Errors.bad_request(conn)
      end
    else
      _ -> Errors.invalid(conn, %{request: ["requires a JSON object"]})
    end
  end

  def open_api_operation(:index) do
    parameters =
      Operations.path_parameters(id: Schemas.floor_id()) ++
        Operations.pagination_parameters(key())

    response = Operations.page_schema(ref("FloorSecret"), key())
    Operations.build(:list_secrets, parameters, response, 200, nil)
  end

  def open_api_operation(:update),
    do: mutation(:set_secret, Operations.request_body(ref("SetFloorSecret")))

  def open_api_operation(:delete), do: mutation(:delete_secret, nil)

  defp mutation(name, body) do
    parameters =
      Operations.path_parameters(id: Schemas.floor_id()) ++
        [Operations.path_parameter(:name, key(), "Secret name")]

    response = Schemas.data_schema(ref("FloorSecret"))
    Operations.build(name, parameters, response, 200, body)
  end

  defp write_secret(conn, scope, id, body) do
    with {:ok, value} <- decode_secret(body),
         {:ok, metadata} <- Floors.set_secret(scope, id, conn.path_params["name"], value) do
      respond(conn, {:ok, metadata}, :ok, FloorSecretResponse)
    else
      {:error, :invalid_secret_value} ->
        Errors.invalid(conn, %{value: ["requires one string value"]})

      {:error, :invalid_secret_json} ->
        Errors.bad_request(conn)

      {:error, reason} ->
        Errors.context(conn, reason)
    end
  end

  defp decode_secret(<<>>), do: {:error, :invalid_secret_value}

  defp decode_secret(body) do
    object_finish = fn fields, acc -> {{:object, fields}, acc} end

    case JSON.decode(body, nil, object_finish: object_finish) do
      {{:object, [{"value", value}]}, nil, ""} when is_binary(value) -> {:ok, value}
      {_value, nil, ""} -> {:error, :invalid_secret_value}
      _result -> {:error, :invalid_secret_json}
    end
  end
end
