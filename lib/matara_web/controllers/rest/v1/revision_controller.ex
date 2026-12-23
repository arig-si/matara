defmodule MataraWeb.Rest.V1.RevisionController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Schemas, only: [ref: 1]

  alias Matara.OpenApiSchema.ExtensionReferenceStatusResponse
  alias Matara.OpenApiSchema.RevisionResponse
  alias Matara.OpenApiSchema.SecretReferenceStatusResponse
  alias Matara.Revisions
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas

  @settings [:runtime, :handoff_rounds, :load_on_start]

  plug :require_json_object

  def index(conn, scope, %{id: id} = params),
    do:
      respond(
        conn,
        Revisions.list_revisions(scope, id, page_params(params)),
        :ok,
        RevisionResponse
      )

  def update(conn, scope, %{id: id}) do
    revision = Revisions.get_revision!(scope, id)

    with {:ok, revision} <- Revisions.update_revision(scope, revision, conn.body_params),
         do: respond(conn, {:ok, revision}, :ok, RevisionResponse)
  end

  def fork(conn, scope, %{id: id}),
    do: respond(conn, Revisions.fork_revision(scope, id), :created, RevisionResponse)

  def secret_references(conn, scope, %{id: id} = params),
    do:
      respond(
        conn,
        Revisions.list_secret_references(scope, id, page_params(params)),
        :ok,
        SecretReferenceStatusResponse
      )

  def extension_references(conn, scope, %{id: id} = params),
    do:
      respond(
        conn,
        Revisions.list_extension_references(scope, id, page_params(params)),
        :ok,
        ExtensionReferenceStatusResponse
      )

  def open_api_operation(:index),
    do:
      Operations.page(
        :list_revisions,
        "Revision",
        [id: Schemas.floor_id()],
        [],
        Schemas.revision_id()
      )

  def open_api_operation(:update) do
    Operations.write(
      :update_revision,
      "Revision",
      [id: Schemas.revision_id()],
      Schemas.object(Map.take(RevisionResponse.schema().properties, @settings), []),
      description: "Updates settings on an editable Revision. Runtime is replaced whole."
    )
  end

  def open_api_operation(:fork) do
    Operations.write(:fork_revision, "Revision", [id: Schemas.revision_id()], nil,
      status: 201,
      description: "Copies configuration into the next editable Revision of the Floor."
    )
  end

  def open_api_operation(:secret_references) do
    parameters =
      Operations.path_parameters(id: Schemas.revision_id()) ++
        Operations.pagination_parameters(Schemas.key())

    response = Operations.page_schema(ref("SecretReferenceStatus"), Schemas.key())
    Operations.build(:list_secret_references, parameters, response, 200, nil)
  end

  def open_api_operation(:extension_references) do
    params =
      Operations.path_parameters(id: Schemas.revision_id()) ++
        Operations.pagination_parameters(ref("ExtensionIdentifier"))

    %{
      Operations.build(
        :list_extension_references,
        params,
        Operations.page_schema(
          ref("ExtensionReferenceStatus"),
          ExtensionReferenceStatusResponse.schema().properties.identifier
        ),
        200,
        nil
      )
      | description:
          "For users with access to the Revision. Lists distinct references in ascending ASCII identifier order with live registration status."
    }
  end
end
