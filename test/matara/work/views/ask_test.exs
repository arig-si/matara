defmodule Matara.Work.Views.AskTest do
  use ExUnit.Case, async: true

  alias Ecto.Multi
  alias Matara.Work.Events.AskAnswered
  alias Matara.Work.Events.AskAsked
  alias Matara.Work.Events.AskClosed
  alias Matara.Work.Events.WorkItemAccepted
  alias Matara.Work.Ids
  alias Matara.Work.Views.Ask

  setup do
    %{
      id: Ids.new_ask_id(),
      work_order_id: Ids.new_work_order_id(),
      work_item_id: Ids.new_work_item_id()
    }
  end

  test "inserts the Ask when it is asked", ctx do
    asking_station_id = Ecto.UUID.generate()
    asked_to_id = Ecto.UUID.generate()
    regarding_id = Ids.new_ask_id()
    text_id = Ecto.UUID.generate()
    at = DateTime.utc_now()

    event = %AskAsked{
      ask_id: ctx.id,
      work_order_id: ctx.work_order_id,
      work_item_id: ctx.work_item_id,
      asking_work_item_id: ctx.work_item_id,
      asking_station_id: asking_station_id,
      asked_to_kind: :station,
      asked_to_id: asked_to_id,
      asked_to_work_item_id: ctx.work_item_id,
      text_id: text_id,
      wait: true,
      regarding_id: regarding_id,
      asked_at: at
    }

    id = ctx.id

    assert [{{Ask, ^id, :asked}, {:insert, changeset, opts}}] =
             Multi.new() |> Ask.project(event) |> Multi.to_list()

    {work_order_id, work_item_id} = {ctx.work_order_id, ctx.work_item_id}

    assert %Ask{
             id: ^id,
             work_order_id: ^work_order_id,
             work_item_id: ^work_item_id,
             asking_work_item_id: ^work_item_id,
             asking_station_id: ^asking_station_id,
             asked_to_kind: :station,
             asked_to_id: ^asked_to_id,
             asked_to_work_item_id: ^work_item_id,
             text_id: ^text_id,
             wait: true,
             regarding_id: ^regarding_id,
             asked_at: ^at,
             state: :open
           } = Ecto.Changeset.apply_changes(changeset)

    assert opts[:on_conflict] == :nothing
  end

  test "records the answer and the closing", ctx do
    user_id = Ecto.UUID.generate()
    answer_text_id = Ecto.UUID.generate()
    at = DateTime.utc_now()

    for {event, step, changes} <- [
          {%AskAnswered{
             answer_text_id: answer_text_id,
             answered_by_user_id: user_id,
             answered_at: at
           }, :answered,
           [
             state: :answered,
             answer_text_id: answer_text_id,
             answered_by_user_id: user_id,
             answered_at: at
           ]},
          {%AskClosed{reason: :cancelled}, :closed, [state: :closed, close_reason: :cancelled]}
        ] do
      event = struct!(event, ask_id: ctx.id, work_order_id: ctx.work_order_id)
      id = ctx.id

      assert [{{Ask, ^id, ^step}, {:update_all, query, [set: set], []}}] =
               Multi.new() |> Ask.project(event) |> Multi.to_list()

      assert set == changes

      assert inspect(query) =~ "where: a0.id == ^"
    end
  end

  test "leaves the Multi unchanged for events it does not use", ctx do
    multi = Multi.put(Multi.new(), :before, 1)
    event = %WorkItemAccepted{work_item_id: ctx.work_item_id, work_order_id: ctx.work_order_id}
    assert Ask.project(multi, event) == multi
  end
end
