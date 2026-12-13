defmodule MataraWeb.RuntimeApi.V1.FloorController do
  use MataraWeb.Rest.Controller

  alias Matara.CrossContext
  alias MataraWeb.Rest.Operations

  def index(conn, scope, params),
    do: respond(conn, CrossContext.list_all_floors(scope, page_params(params)))

  def open_api_operation(:index), do: Operations.page(:list_runtime_floors, "Floor", [])
end
