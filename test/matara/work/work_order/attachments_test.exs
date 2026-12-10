defmodule Matara.Work.WorkOrder.AttachmentsTest do
  use ExUnit.Case, async: true

  alias Matara.Work.Events.Attachment
  alias Matara.Work.Events.WorkItemCreated
  alias Matara.Work.Events.WorkItemReturned
  alias Matara.Work.Ids
  alias Matara.Work.WorkOrder
  alias Matara.WorkTexts

  @input String.duplicate("a", 64)
  @returned String.duplicate("b", 64)
  @other String.duplicate("c", 64)

  setup do
    root = Ids.new_work_item_id()
    work_order_id = Ids.new_work_order_id()

    {:ok, events} =
      WorkOrder.submit_work_order(
        %WorkOrder{id: work_order_id},
        WorkTexts.refer(
          %{
            floor_id: Ecto.UUID.generate(),
            revision_id: Ecto.UUID.generate(),
            station_id: Ecto.UUID.generate(),
            customer_id: nil,
            due_on: nil,
            title: "Delivery",
            request: "Prepare the delivery",
            acceptance: nil,
            profile: "default",
            budget_nano: 100,
            root_work_item_id: root,
            submitted_by_user_id: Ecto.UUID.generate(),
            attachments: [file("Address", @input), url("Map", "https://example.com/map")]
          },
          work_order_id
        )
      )

    %{work_order: rebuild(%WorkOrder{}, events), events: events, root: root}
  end

  defp file(label, sha256), do: %Attachment{label: label, file_sha256: sha256}
  defp url(label, url), do: %Attachment{label: label, url: url}

  defp rebuild(work_order, events),
    do: Enum.reduce(events, work_order, &WorkOrder.apply_event(&2, &1))

  defp act(work_order, action, params) do
    with {:ok, events} <-
           apply(WorkOrder, action, [work_order, WorkTexts.refer(params, work_order.id)]),
         do: {:ok, events, rebuild(work_order, events)}
  end

  defp act!(work_order, action, params) do
    {:ok, _events, work_order} = act(work_order, action, params)
    work_order
  end

  defp child(root, attachments) do
    %{
      work_item_id: root,
      child_work_item_id: Ids.new_work_item_id(),
      station_id: Ecto.UUID.generate(),
      title: "Packing",
      request: "Pack the delivery",
      acceptance: nil,
      profile: "default",
      budget_nano: 40,
      attachments: attachments
    }
  end

  defp committed(work_order, root),
    do: act!(work_order, :commit_work_item, %{work_item_id: root, understanding: "I will"})

  test "the root Work Item's event refers to what the member attached", %{events: events} do
    assert [_, _, %WorkItemCreated{attachments: attachments}] = events

    assert attachments == [
             %Attachment{label: "Address", file_sha256: @input},
             %Attachment{label: "Map", url: "https://example.com/map"}
           ]
  end

  test "a supplier attaches to a child only Files its Work Item can read", ctx do
    url = url("Map", "https://example.com/map")

    assert {:error, {:rule, "attachments[1].file_sha256 must be the SHA-256 digest" <> _}} =
             act(
               ctx.work_order,
               :create_child_work_item,
               child(ctx.root, [url, file("X", @other)])
             )

    assert {:ok, [%WorkItemCreated{attachments: [^url, %{file_sha256: @input}]}], _} =
             act(
               ctx.work_order,
               :create_child_work_item,
               child(ctx.root, [url, file("A", @input)])
             )
  end

  test "a supplier returns only Files its Work Item can read", ctx do
    work_order = committed(ctx.work_order, ctx.root)

    assert {:error, {:rule, "attachments[0].file_sha256 must be the SHA-256 digest" <> _}} =
             act(work_order, :return_work_item, %{
               work_item_id: ctx.root,
               result: "Done",
               attachments: [file("X", @other)]
             })

    assert {:ok, [%WorkItemReturned{attachments: [%{file_sha256: @input}]}], _} =
             act(work_order, :return_work_item, %{
               work_item_id: ctx.root,
               result: "Done",
               attachments: [file("Address", @input)]
             })
  end

  test "a Work Item can read the Files it returned in every attempt", ctx do
    returned = %WorkItemReturned{
      work_item_id: ctx.root,
      work_order_id: ctx.work_order.id,
      attempt: 1,
      state: :in_review,
      attachments: [file("Photo", @returned)]
    }

    work_order =
      ctx.work_order
      |> committed(ctx.root)
      |> rebuild([returned])
      |> act!(:reject_work_item, %{work_item_id: ctx.root, reason: "No", rejected_by_user_id: nil})

    assert work_order.work_items[ctx.root].file_sha256s == [@input, @returned]

    assert {:ok, _events, _work_order} =
             act(work_order, :create_child_work_item, child(ctx.root, [file("P", @returned)]))
  end
end
