defmodule MataraWeb.Rest.V1.ItemController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Schemas, only: [object: 1, object: 2, required_text: 1]

  alias Matara.CrossContext
  alias Matara.Runtime
  alias Matara.Work
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas
  alias OpenApiSpex.Operation
  alias OpenApiSpex.Schema

  plug :require_json_object

  def index(conn, scope, %{id: id} = params) do
    with {:ok, page} <- Work.list_work_items(scope, id, page_params(params)) do
      ids = Enum.map(page.data, & &1.id)

      render(conn, :index,
        page: page,
        runs: Runtime.current_runs(ids),
        waiting: Runtime.approval_waiting_work_item_ids(ids)
      )
    end
  end

  def show(conn, scope, %{id: id}) do
    item = Work.get_work_item!(scope, id)

    render(conn, :show,
      item: item,
      run: Runtime.current_run(item.id),
      approval_waiting: MapSet.member?(Runtime.approval_waiting_work_item_ids([item.id]), item.id)
    )
  end

  def children(conn, scope, %{id: id} = params) do
    with {:ok, page} <- Work.list_children(scope, id, page_params(params)),
         do: render(conn, :children, page: page)
  end

  def act(conn, scope, %{id: id, action: action}) do
    with {:ok, item} <- CrossContext.act_on_item(scope, id, action, conn.body_params),
         do: render(conn, :item, item: item, run: Runtime.current_run(item.id))
  end

  def open_api_operation(:index),
    do: Operations.page(:list_items, "ItemListEntry", id: Schemas.work_order_id())

  def open_api_operation(:show),
    do: Operations.read(:get_item, "ItemDetail", id: Schemas.work_item_id())

  def open_api_operation(:children),
    do: Operations.page(:list_children, "ChildAllocation", id: Schemas.work_item_id())

  def open_api_operation(:act) do
    action =
      Operation.parameter(:action, :path, Schemas.enum(Schemas.actions()), "Work Item action",
        required: true
      )

    description = """
    Amend takes reply and can change title, request, and acceptance.
    Reject takes reason. Cancel and retry take an optional reason.
    Change budget takes a signed delta_nano.
    Accept takes an empty object. Note takes text.
    """

    bodies = Schemas.actions() |> Enum.map(&action_body/1) |> Enum.uniq()
    body = Operations.request_body(%Schema{type: :object, anyOf: bodies}, description)

    response = Schemas.data_schema(Schemas.ref("Item"))

    Operations.build(
      :act,
      Operations.path_parameters(id: Schemas.work_item_id()) ++ [action],
      response,
      200,
      body
    )
  end

  defp action_body("amend") do
    object(
      %{
        reply: required_text(100_000),
        title: required_text(1_000),
        request: required_text(100_000),
        acceptance: Schemas.text(100_000)
      },
      [:reply]
    )
  end

  defp action_body("reject"), do: object(%{reason: required_text(100_000)})

  defp action_body(action) when action in ["cancel", "retry"],
    do: object(%{reason: Schemas.nullable(Schemas.text(100_000))}, [])

  defp action_body("change_budget"), do: object(%{delta_nano: Schemas.signed_integer()})
  defp action_body("accept"), do: object(%{})
end
