defmodule MataraWeb.Rest.V1.ItemController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.Schemas, only: [object: 1, object: 2, required_text: 1]

  alias Matara.CrossContext
  alias Matara.Work
  alias MataraWeb.Rest.Operations
  alias MataraWeb.Rest.Schemas
  alias OpenApiSpex.Operation
  alias OpenApiSpex.Schema

  plug :require_json_object

  def index(conn, scope, %{id: id} = params) do
    with {:ok, page} <- CrossContext.list_items(scope, id, page_params(params)),
         do: render(conn, :index, page: page)
  end

  def show(conn, scope, %{id: id}) do
    item = Work.get_work_item!(scope, id)
    waiting? = MapSet.member?(Work.approval_waiting_work_item_ids([item.id]), item.id)
    render(conn, :show, item: {item, waiting?})
  end

  def children(conn, scope, %{id: id} = params) do
    with {:ok, page} <- Work.list_children(scope, id, page_params(params)),
         do: render(conn, :children, page: page)
  end

  def create_child(conn, scope, %{id: id}) do
    with {:ok, child} <- Work.create_child(scope, id, conn.body_params) do
      conn |> put_status(:created) |> render(:item, item: child)
    end
  end

  def act(conn, scope, %{id: id, action: action}) do
    with {:ok, item} <- Work.act(scope, id, action, conn.body_params),
         {:ok, view} <- push_back_view(scope, id, action),
         do: render(conn, :act, item: item, push_back_view: view)
  end

  defp push_back_view(scope, id, "push_back"), do: Work.get_runner_view(scope, id)
  defp push_back_view(_scope, _id, _action), do: {:ok, nil}

  def open_api_operation(:index), do: Operations.page(:list_items, "ItemListEntry", [:id])
  def open_api_operation(:show), do: Operations.read(:get_item, "ItemDetail", [:id])

  def open_api_operation(:children), do: Operations.page(:list_children, "ChildAllocation", [:id])

  def open_api_operation(:create_child) do
    fields =
      Map.merge(Schemas.work_item_input(), %{
        supplying_station_id: Schemas.id(),
        supplier: required_text(64)
      })

    schema = object(fields, [:title, :request, :budget_nano])

    schema = %{
      schema
      | oneOf: [
          %Schema{required: [:supplying_station_id]},
          %Schema{required: [:supplier]}
        ]
    }

    Operations.write(:create_child, "Item", [:id], schema, status: 201)
  end

  def open_api_operation(:act) do
    action =
      Operation.parameter(:action, :path, Schemas.enum(Schemas.actions()), "Work Item action",
        required: true
      )

    description = """
    Commit takes understanding. Push back takes reasons.
    Return takes result and optional attachments.
    Amend takes reply and can change title, request, and acceptance.
    Reject takes reason. Cancel and retry take an optional reason.
    Change budget takes a signed delta_nano. Change profile takes profile.
    Accept takes an empty object. Note takes text.
    """

    bodies = Schemas.actions() |> Enum.map(&action_body/1) |> Enum.uniq()
    body = Operations.request_body(%Schema{type: :object, anyOf: bodies}, description)

    response =
      Schemas.data_schema(%Schema{oneOf: [Schemas.ref("Item"), Schemas.ref("PushBackItem")]})

    Operations.build(:act, Operations.path_parameters([:id]) ++ [action], response, 200, body)
  end

  defp action_body("commit"), do: object(%{understanding: required_text(100_000)})
  defp action_body("push_back"), do: object(%{reasons: required_text(100_000)})

  defp action_body("return") do
    object(
      %{
        result: required_text(100_000),
        attachments: Schemas.attachments()
      },
      [:result]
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
  defp action_body("change_profile"), do: object(%{profile: Schemas.key()})
  defp action_body("accept"), do: object(%{})
end
