defmodule MataraWeb.Rest.V1.WorkbenchProviderController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Operations, only: [write: 5]
  import MataraWeb.Rest.Schemas, only: [ref: 1]

  alias Matara.WorkbenchProviders
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas

  plug :require_json_object

  def index(conn, scope, _params) do
    with providers when is_list(providers) <- WorkbenchProviders.list_workbench_providers(scope),
         do: render(conn, :index, workbench_providers: providers)
  end

  def show(conn, scope, %{id: id}) do
    provider = WorkbenchProviders.get_workbench_provider!(scope, id)
    render(conn, :show, workbench_provider: provider)
  end

  def create(conn, scope, _params) do
    with {:ok, provider} <-
           WorkbenchProviders.create_workbench_provider(scope, conn.body_params),
         do: conn |> put_status(:created) |> render(:show, workbench_provider: provider)
  end

  def update(conn, scope, %{id: id}) do
    provider = WorkbenchProviders.get_workbench_provider!(scope, id)

    with {:ok, provider} <-
           WorkbenchProviders.update_workbench_provider(scope, provider, conn.body_params),
         do: render(conn, :show, workbench_provider: provider)
  end

  def delete(conn, scope, %{id: id}) do
    provider = WorkbenchProviders.get_workbench_provider!(scope, id)

    with {:ok, provider} <- WorkbenchProviders.delete_workbench_provider(scope, provider),
         do: render(conn, :show, workbench_provider: provider)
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
      Operations.read(:get_workbench_provider, "WorkbenchProvider", path())
      | description: "Get a Workbench Provider"
    }

  def open_api_operation(:create) do
    schema = Schemas.object(Schemas.workbench_provider_fields(), [:name])

    write(:create_workbench_provider, "WorkbenchProvider", [], schema,
      status: 201,
      description: "Create a Workbench Provider"
    )
  end

  def open_api_operation(:update) do
    schema = Schemas.object(Schemas.workbench_provider_fields(), [])

    write(:update_workbench_provider, "WorkbenchProvider", path(), schema,
      description:
        "Update a Workbench Provider. If provided, floor_grants replaces all Floor grants."
    )
  end

  def open_api_operation(:delete) do
    write(:delete_workbench_provider, "WorkbenchProvider", path(), nil,
      description: "Delete a Workbench Provider"
    )
  end

  defp path, do: [id: Schemas.workbench_provider_id()]
end
