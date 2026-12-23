defmodule MataraWeb.RuntimeApi.V1.RevisionController do
  use MataraWeb.Rest.Controller

  alias Matara.OpenApiSchema.RevisionResponse
  alias Matara.Revisions
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas

  def show(conn, scope, %{id: id}),
    do: respond(conn, Revisions.fetch_revision(scope, id), :ok, RevisionResponse)

  def open_api_operation(:show),
    do: Operations.read(:get_runtime_revision, "Revision", id: Schemas.revision_id())
end
