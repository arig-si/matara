defmodule MataraWeb.RuntimeApi.V1.StationController do
  use MataraWeb.Rest.Controller

  alias Matara.OpenApiSchema.RuntimeStationResponse
  alias Matara.Revisions
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas

  def show(conn, scope, %{id: id}),
    do: respond(conn, Revisions.fetch_runtime_station(scope, id), :ok, RuntimeStationResponse)

  def open_api_operation(:show),
    do: Operations.read(:get_runtime_station, "RuntimeStation", id: Schemas.id())
end
