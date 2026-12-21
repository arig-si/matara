defmodule MataraWeb.Rest.V1.WorkbenchProviderTokenController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Schemas, only: [ref: 1]

  alias Matara.OpenApiSchema.IssuedWorkbenchProviderTokenResponse
  alias Matara.OpenApiSchema.WorkbenchProviderTokenResponse
  alias Matara.WorkbenchProviders
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas

  plug :require_json_object

  def index(conn, scope, %{id: id}) do
    provider = WorkbenchProviders.get_workbench_provider!(scope, id)

    with tokens when is_list(tokens) <-
           WorkbenchProviders.list_workbench_provider_tokens(scope, provider),
         do: respond(conn, {:ok, tokens}, :ok, Schemas.array(WorkbenchProviderTokenResponse))
  end

  def create(conn, scope, %{id: id}) do
    provider = WorkbenchProviders.get_workbench_provider!(scope, id)

    respond(
      conn,
      WorkbenchProviders.create_workbench_provider_token(scope, provider, conn.body_params),
      :created,
      IssuedWorkbenchProviderTokenResponse
    )
  end

  def open_api_operation(:index) do
    schema = Schemas.data_schema(Schemas.array(ref("WorkbenchProviderToken")))

    %{
      Operations.build(
        :list_workbench_provider_tokens,
        Operations.path_parameters(id: Schemas.workbench_provider_id()),
        schema,
        200,
        nil
      )
      | description: "Owner only. Ordered by ID."
    }
  end

  def open_api_operation(:create) do
    Operations.write(
      :issue_workbench_provider_token,
      "IssuedWorkbenchProviderToken",
      [id: Schemas.workbench_provider_id()],
      Schemas.object(Map.take(WorkbenchProviderTokenResponse.schema().properties, [:name])),
      status: 201,
      description:
        "Owner only. Issues a new bearer. The provider's other bearers stay valid. " <>
          "The bearer is returned only in this response."
    )
  end
end
