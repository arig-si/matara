defmodule MataraWeb.Rest.V1.StationController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Operations, only: [write: 4, write: 5]

  alias Matara.Revisions
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas
  alias OpenApiSpex.Schema

  plug :require_json_object when action not in [:create, :update]

  def index(conn, scope, %{id: id} = params),
    do: respond(conn, Revisions.list_stations(scope, id, page_params(params)))

  def create(conn, scope, %{id: id}) do
    with_private_body(conn, fn conn, attrs ->
      revision = Revisions.get_revision!(scope, id)
      attrs = Map.put(attrs, "revision_id", revision.id)

      with {:ok, station} <- Revisions.create_station(scope, attrs),
           do: conn |> put_status(:created) |> render(:show, station: station)
    end)
  end

  def update(conn, scope, %{id: id}) do
    with_private_body(conn, fn conn, attrs ->
      station = Revisions.get_station!(scope, id)

      with {:ok, station} <- Revisions.update_station(scope, station, attrs),
           do: render(conn, :show, station: station)
    end)
  end

  def delete(conn, scope, %{id: id}) do
    station = Revisions.get_station!(scope, id)

    with {:ok, station} <- Revisions.delete_station(scope, station),
         do: render(conn, :show, station: station)
  end

  def setup(conn, scope, %{id: id}), do: respond(conn, Revisions.station_setup(scope, id))

  def open_api_operation(:index) do
    station = %Schema{oneOf: [Schemas.ref("Station"), Schemas.ref("RunnerStationTopology")]}

    parameters =
      Operations.path_parameters([:id]) ++ Operations.pagination_parameters(Schemas.id())

    Operations.build(
      :list_stations,
      parameters,
      Operations.page_schema(station, Schemas.id()),
      200,
      nil
    )
  end

  def open_api_operation(:create) do
    schema = Schemas.object(Schemas.station_fields(), [:group_id, :name])
    write(:create_station, "Station", [:id], schema, status: 201)
  end

  def open_api_operation(:update),
    do: write(:update_station, "Station", [:id], Schemas.object(Schemas.station_fields(), []))

  def open_api_operation(:delete) do
    write(:delete_station, "Station", [:id], nil,
      description:
        "Deletes a Station in an editable Revision subject to Root Station restrictions."
    )
  end

  def open_api_operation(:setup), do: Operations.read(:station_setup, "StationSetup", [:id])
end
