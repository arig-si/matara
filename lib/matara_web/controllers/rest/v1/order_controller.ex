defmodule MataraWeb.Rest.V1.OrderController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Schemas, only: [enum: 1, nullable: 1]

  alias Matara.OpenApiSchema.WorkOrderHistoryEntryResponse
  alias Matara.Work
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas
  alias OpenApiSpex.Operation

  plug :require_json_object

  def index(conn, scope, params) do
    params = Map.take(params, ~w(after limit floor_id order))
    with {:ok, page} <- Work.list_work_orders(scope, params), do: render(conn, :index, page: page)
  end

  def create(conn, scope, _params) do
    with {:ok, submitted, version} <- Work.submit_work_order(scope, conn.body_params),
         :ok <- Work.await_work_orders(submitted.id, version),
         :ok <- Work.await_work_items(submitted.id, version),
         :ok <- Work.await_attachments(submitted.id, version) do
      work_order = Work.get_work_order!(scope, submitted.id)
      conn |> put_status(:created) |> render(:show, work_order: work_order)
    end
  end

  def show(conn, scope, %{id: id}),
    do: render(conn, :show, work_order: Work.get_work_order!(scope, id))

  def history(conn, scope, %{id: id} = params) do
    params = Map.take(params, ~w(after before limit order kind))

    with {:ok, page} <- Work.list_history(scope, id, params),
         do: render(conn, :history, page: page)
  end

  def open_api_operation(:index) do
    operation = Operations.page(:list_orders, "WorkOrder", [])

    floor =
      Operation.parameter(
        :floor_id,
        :query,
        Schemas.floor_id(),
        "Only the Work Orders of this Floor"
      )

    order = Operation.parameter(:order, :query, enum(~w(asc desc)), "Work Order id order")
    %{operation | parameters: operation.parameters ++ [floor, order]}
  end

  def open_api_operation(:create) do
    fields =
      Schemas.work_item_input()
      |> Map.merge(Schemas.order_owner_fields())
      |> Map.merge(%{
        floor_id: Schemas.floor_id(),
        revision_id: nullable(Schemas.revision_id()),
        customer_email: Schemas.required_text(160)
      })

    schema = Schemas.object(fields, [:floor_id, :title, :request, :budget_nano])

    operation =
      Operations.write(:submit_order, "WorkOrder", [], schema,
        status: 201,
        description:
          "Every Extension declared by a Station on the selected Revision must be registered."
      )

    put_in(
      operation.responses[409].description,
      "Operation conflicts with current state. A missing Extension is reported with its Station and identifier."
    )
  end

  def open_api_operation(:show),
    do: Operations.read(:get_order, "WorkOrder", id: Schemas.work_order_id())

  def open_api_operation(:history) do
    kind = WorkOrderHistoryEntryResponse.schema().properties.kind

    Operations.history(:list_work_order_history, "WorkOrderHistoryEntry", [
      Operation.parameter(:kind, :query, Schemas.array(kind), "History kinds",
        style: :form,
        explode: false
      )
    ])
  end
end
