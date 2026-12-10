defmodule Matara.Work.TextTest do
  use ExUnit.Case, async: true

  alias Ecto.Multi
  alias Matara.Work.Events.WorkItemAccepted
  alias Matara.Work.Events.WorkItemAmended
  alias Matara.Work.Ids
  alias Matara.Work.Text

  setup do
    %{work_order_id: Ids.new_work_order_id()}
  end

  test "derives the same id for the same body in the same Work Order only", ctx do
    id = Text.id(ctx.work_order_id, "Prepare the delivery")

    assert {:ok, _} = Ecto.UUID.cast(id)
    assert Text.id(ctx.work_order_id, "Prepare the delivery") == id
    refute Text.id(ctx.work_order_id, "Prepare the parcel") == id
    refute Text.id(Ids.new_work_order_id(), "Prepare the delivery") == id
  end

  test "turns the given texts of params into ids and returns their bodies", ctx do
    params = %{reply: "Home", request: nil, acceptance: "", title: "Delivery home"}

    {params, texts} = Text.refer(params, ctx.work_order_id, [:reply, :request, :acceptance])

    reply = Text.id(ctx.work_order_id, "Home")
    acceptance = Text.id(ctx.work_order_id, "")

    assert params == %{
             reply_text_id: reply,
             request_text_id: nil,
             acceptance_text_id: acceptance,
             title: "Delivery home"
           }

    assert texts == %{reply => "Home", acceptance => ""}
  end

  test "inserts the texts an event refers to, once each", ctx do
    {params, texts} =
      Text.refer(%{reply: "Home", request: "Home"}, ctx.work_order_id, [:reply, :request])

    event = %WorkItemAmended{
      work_item_id: Ids.new_work_item_id(),
      work_order_id: ctx.work_order_id,
      reply_text_id: params.reply_text_id,
      request_text_id: params.request_text_id
    }

    assert [{{Text, _ref}, {:insert_all, Text, [row], opts}}] =
             Multi.new() |> Text.insert(event, texts) |> Multi.to_list()

    assert row == %{id: params.reply_text_id, work_order_id: ctx.work_order_id, body: "Home"}
    assert opts[:on_conflict] == :nothing

    accepted = %WorkItemAccepted{work_order_id: ctx.work_order_id}
    assert Text.insert(Multi.new(), accepted, texts) == Multi.new()
  end
end
