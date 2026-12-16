defmodule MataraWeb.RuntimeApi.V1.FloorController do
  use MataraWeb.Rest.Controller

  alias Matara.Floors
  alias MataraWeb.Rest.Operations

  def index(conn, scope, params) do
    with {:ok, page} <- Floors.list_all_floors(scope, page_params(params)),
         do: render(conn, :index, page: page)
  end

  def open_api_operation(:index), do: Operations.page(:list_runtime_floors, "Floor", [])
end
