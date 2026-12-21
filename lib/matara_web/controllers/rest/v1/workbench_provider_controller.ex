defmodule MataraWeb.Rest.V1.WorkbenchProviderController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Operations, only: [write: 5]
  import MataraWeb.Rest.Schemas, only: [ref: 1]

  alias Matara.OpenApiSchema.WorkbenchProviderResponse
  alias Matara.WorkbenchProviders
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas

  plug :require_json_object

  def index(conn, scope, _params) do
    with providers when is_list(providers) <- WorkbenchProviders.list_workbench_providers(scope),
         do: respond(conn, {:ok, providers}, :ok, Schemas.array(WorkbenchProviderResponse))
  end

  def show(conn, scope, %{id: id}) do
    provider = WorkbenchProviders.get_workbench_provider!(scope, id)
    respond(conn, {:ok, provider}, :ok, WorkbenchProviderResponse)
  end

  def create(conn, scope, _params) do
    respond(
      conn,
      WorkbenchProviders.create_workbench_provider(scope, conn.body_params),
      :created,
      WorkbenchProviderResponse
    )
  end

  def update(conn, scope, %{id: id}) do
    provider = WorkbenchProviders.get_workbench_provider!(scope, id)

    respond(
      conn,
      WorkbenchProviders.update_workbench_provider(scope, provider, conn.body_params),
      :ok,
      WorkbenchProviderResponse
    )
  end

  def delete(conn, scope, %{id: id}) do
    provider = WorkbenchProviders.get_workbench_provider!(scope, id)

    respond(
      conn,
      WorkbenchProviders.delete_workbench_provider(scope, provider),
      :ok,
      WorkbenchProviderResponse
    )
  end

  def open_api_operation(:index) do
    schema = Schemas.data_schema(Schemas.array(ref("WorkbenchProvider")))

    %{
      Operations.build(:list_workbench_providers, [], schema, 200, nil)
      | description: "List Workbench Providers"
    }
  end

  def open_api_operation(:show),
    do: %{
      Operations.read(:get_workbench_provider, "WorkbenchProvider",
        id: Schemas.workbench_provider_id()
      )
      | description: "Get a Workbench Provider"
    }

  def open_api_operation(:create) do
    schema = Schemas.object(fields(), [:name])

    write(:create_workbench_provider, "WorkbenchProvider", [], schema,
      status: 201,
      description: "Create a Workbench Provider"
    )
  end

  def open_api_operation(:update) do
    schema = Schemas.object(fields(), [])

    write(
      :update_workbench_provider,
      "WorkbenchProvider",
      [id: Schemas.workbench_provider_id()],
      schema,
      description:
        "Update a Workbench Provider. If provided, floor_grants replaces all Floor grants."
    )
  end

  def open_api_operation(:delete) do
    write(
      :delete_workbench_provider,
      "WorkbenchProvider",
      [id: Schemas.workbench_provider_id()],
      nil,
      description: "Delete a Workbench Provider"
    )
  end

  defp fields, do: Map.delete(WorkbenchProviderResponse.schema().properties, :id)
end
