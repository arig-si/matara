defmodule MataraWeb.Rest.V1.RunController do
  use MataraWeb.Rest.Controller

  alias Matara.OpenApiSchema.CurrentRunResponse
  alias Matara.Runtime
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas

  def index(conn, scope, %{id: id} = params) do
    with {:ok, page} <- Runtime.list_current_runs(scope, id, page_params(params)),
         do: json(conn, as_page(page, CurrentRunResponse))
  end

  def show(conn, scope, %{id: id}),
    do: json(conn, as_data(Runtime.get_current_run!(scope, id), CurrentRunResponse))

  def open_api_operation(:index),
    do: Operations.page(:list_runs, "CurrentRun", id: Schemas.work_order_id())

  def open_api_operation(:show),
    do: Operations.read(:get_run, "CurrentRun", id: Schemas.work_item_id())
end
