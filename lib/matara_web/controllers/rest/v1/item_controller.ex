defmodule MataraWeb.Rest.V1.ItemController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Schemas, only: [object: 1, object: 2, required_text: 1]

  alias Matara.CrossContext
  alias Matara.Runtime
  alias Matara.Work
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas

  plug :require_json_object

  def index(conn, scope, %{id: id} = params) do
    with {:ok, page} <- CrossContext.list_work_item_statuses(scope, id, page_params(params)),
         do: render(conn, :index, page: page)
  end

  def show(conn, scope, %{id: id}) do
    render(conn, :show, status: CrossContext.get_work_item_status!(scope, id))
  end

  def children(conn, scope, %{id: id} = params) do
    with {:ok, page} <- Work.list_children(scope, id, page_params(params)),
         do: render(conn, :children, page: page)
  end

  def amend(conn, scope, params), do: act(conn, scope, params, "amend")
  def accept(conn, scope, params), do: act(conn, scope, params, "accept")
  def reject(conn, scope, params), do: act(conn, scope, params, "reject")
  def cancel(conn, scope, params), do: act(conn, scope, params, "cancel")
  def change_budget(conn, scope, params), do: act(conn, scope, params, "change_budget")
  def retry(conn, scope, params), do: act(conn, scope, params, "retry")

  defp act(conn, scope, %{id: id}, action) do
    with {:ok, item} <- CrossContext.act_on_item(scope, id, action, conn.body_params),
         do: render(conn, :item, item: item, status: Runtime.work_item_status(item))
  end

  def open_api_operation(:index),
    do: Operations.page(:list_items, "WorkItemListEntry", id: Schemas.work_order_id())

  def open_api_operation(:show),
    do: Operations.read(:get_item, "WorkItemDetail", id: Schemas.work_item_id())

  def open_api_operation(:children),
    do: Operations.page(:list_children, "ChildWorkItem", id: Schemas.work_item_id())

  def open_api_operation(:amend) do
    command(
      :amend_item,
      object(
        %{
          reply: required_text(100_000),
          title: required_text(1_000),
          request: required_text(100_000),
          acceptance: Schemas.text(100_000)
        },
        [:reply]
      ),
      "Amend takes reply and can change title, request, and acceptance."
    )
  end

  def open_api_operation(:accept),
    do: command(:accept_item, object(%{}), "Accept takes an empty object.")

  def open_api_operation(:reject) do
    command(:reject_item, object(%{reason: required_text(100_000)}), "Reject takes reason.")
  end

  def open_api_operation(:cancel) do
    command(
      :cancel_item,
      object(%{reason: Schemas.nullable(Schemas.text(100_000))}, []),
      "Cancel takes an optional reason."
    )
  end

  def open_api_operation(:change_budget) do
    command(
      :change_item_budget,
      object(%{delta_nano: Schemas.signed_integer()}),
      "Change budget takes a signed delta_nano."
    )
  end

  def open_api_operation(:retry) do
    command(
      :retry_item,
      object(%{reason: Schemas.nullable(Schemas.text(100_000))}, []),
      "Retry takes an optional reason."
    )
  end

  defp command(name, schema, description) do
    response = Schemas.data_schema(Schemas.ref("WorkItem"))
    body = Operations.request_body(schema, description)

    %{
      Operations.build(
        name,
        Operations.path_parameters(id: Schemas.work_item_id()),
        response,
        200,
        body
      )
      | description: description
    }
  end
end
