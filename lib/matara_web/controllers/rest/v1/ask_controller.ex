defmodule MataraWeb.Rest.V1.AskController do
  use MataraWeb.Rest.Controller

  alias Matara.OpenApiSchema.AskResponse
  alias Matara.Work
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas
  alias OpenApiSpex.Operation

  plug :require_json_object

  def index(conn, scope, %{id: id}) do
    with {:ok, page} <- Work.list_asks(scope, id, conn.query_params),
         do: render(conn, :index, page: page)
  end

  def answer(conn, scope, %{id: id}) do
    with {:ok, work_order, version} <- Work.answer_ask(scope, id, conn.body_params),
         :ok <- Work.await_asks(work_order.id, version),
         {:ok, ask} <- Work.fetch_ask(scope, id),
         do: render(conn, :show, ask: ask)
  end

  def open_api_operation(:index) do
    state =
      Operation.parameter(:state, :query, AskResponse.schema().properties.state, "Ask state")

    addressed_to =
      Operation.parameter(:addressed_to, :query, Schemas.enum(["me"]), "Asks for you")

    Operations.page(:list_asks, "Ask", [id: Schemas.work_order_id()], [state, addressed_to])
  end

  def open_api_operation(:answer) do
    schema = Schemas.object(%{answer: Schemas.required_text(20_000)})
    Operations.write(:answer_ask, "Ask", [id: Schemas.work_id("ask")], schema)
  end
end
