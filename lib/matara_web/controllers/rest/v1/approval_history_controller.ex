defmodule MataraWeb.Rest.V1.ApprovalHistoryController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.ViewHelpers, only: [as_history: 2]

  alias Matara.OpenApiSchema.ApprovalHistoryEntryResponse
  alias Matara.Runtime
  alias MataraWeb.Rest.Operations

  def index(conn, scope, %{id: id}) do
    with {:ok, page} <- Runtime.list_approval_history(scope, id, conn.query_params),
         do: json(conn, as_history(page, ApprovalHistoryEntryResponse))
  end

  def open_api_operation(:index),
    do: Operations.history(:list_approval_history, "ApprovalHistoryEntry", [])
end
