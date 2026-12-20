defmodule MataraWeb.Rest.V1.OrderController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Schemas, only: [enum: 1, id: 0, integer: 1, nullable: 1]

  alias Matara.CrossContext
  alias Matara.Runtime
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
    with {:ok, submitted, _version} <- Work.submit_work_order(scope, conn.body_params) do
      work_order = Work.get_work_order!(scope, submitted.id)
      conn |> put_status(:created) |> render(:show, work_order: work_order)
    end
  end

  def show(conn, scope, %{id: id}) do
    order = Work.get_work_order!(scope, id)

    render(conn, :detail,
      order: %{order | approval_waiting: Runtime.work_order_approval_waiting?(order.id)}
    )
  end

  def history(conn, scope, %{id: id} = params) do
    params = Map.take(params, ~w(after before limit order kind))

    with {:ok, page} <- CrossContext.list_history(scope, id, params),
         do: render(conn, :history, page: page)
  end

  def open_api_operation(:index) do
    operation = Operations.page(:list_orders, "WorkOrder", [])
    floor = Operation.parameter(:floor_id, :query, id(), "Only the Work Orders of this Floor")
    order = Operation.parameter(:order, :query, enum(~w(asc desc)), "Work Order id order")
    %{operation | parameters: operation.parameters ++ [floor, order]}
  end

  def open_api_operation(:create) do
    fields =
      Schemas.work_item_input()
      |> Map.merge(Schemas.order_owner_fields())
      |> Map.merge(%{
        floor_id: id(),
        revision_id: nullable(id()),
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
    do: Operations.read(:get_order, "WorkOrderDetail", id: Schemas.work_order_id())

  def open_api_operation(:history) do
    parameters =
      Operations.path_parameters(id: Schemas.work_order_id()) ++
        Operations.pagination_parameters(%{integer(0) | default: 0}) ++
        [
          Operation.parameter(:before, :query, integer(1), "Exclusive upper sequence bound"),
          Operation.parameter(
            :order,
            :query,
            %{enum(~w(asc desc)) | default: "asc"},
            "Sequence order"
          ),
          Operation.parameter(
            :kind,
            :query,
            Schemas.array(enum(CrossContext.history_kinds())),
            "History kinds",
            style: :form,
            explode: false
          )
        ]

    fields = %{
      data: Schemas.array(Schemas.ref("Event")),
      next_after: nullable(integer(1)),
      next_before: nullable(integer(1))
    }

    Operations.build(
      :list_events,
      parameters,
      Schemas.object(fields, [:data, :next_after]),
      200,
      nil
    )
  end
end
