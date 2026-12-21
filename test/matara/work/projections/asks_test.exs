defmodule Matara.Work.Projections.AsksTest do
  use ExUnit.Case, async: true

  alias Ecto.Multi
  alias Matara.Ids
  alias Matara.Work.Events.AskAnswered
  alias Matara.Work.Events.AskAsked
  alias Matara.Work.Events.AskClosed
  alias Matara.Work.Events.WorkItemAccepted
  alias Matara.Work.History
  alias Matara.Work.Projections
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

    %{id: id, work_order_id: work_order_id, work_item_id: work_item_id} = ctx

    assert [ask: {:insert, changeset, opts}, work_order_id: {:put, ^work_order_id}] =
             project(Multi.new(), event)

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

    for {event, changes} <- [
          {%AskAnswered{
             answer_text_id: answer_text_id,
             answered_by_user_id: user_id,
             answered_at: at
           },
           [
             state: :answered,
             answer_text_id: answer_text_id,
             answered_by_user_id: user_id,
             answered_at: at
           ]},
          {%AskClosed{reason: :cancelled}, [state: :closed, close_reason: :cancelled]}
        ] do
      event = struct!(event, ask_id: ctx.id, work_order_id: ctx.work_order_id)
      work_order_id = ctx.work_order_id

      assert [
               ask: {:update_all, query, [set: set], []},
               work_order_id: {:put, ^work_order_id}
             ] = project(Multi.new(), event)

      assert set == changes

      assert inspect(query) =~ "where: a0.id == ^"
    end
  end

  test "leaves the Multi unchanged for events it does not use", ctx do
    multi = Multi.put(Multi.new(), :before, 1)
    event = %WorkItemAccepted{work_item_id: ctx.work_item_id, work_order_id: ctx.work_order_id}
    assert project(multi, event) == Multi.to_list(multi)
  end

  test "tells the Work Order's page after a commit", ctx do
    id = to_string(ctx.work_order_id)
    Phoenix.PubSub.subscribe(Matara.PubSub, History.topic(id))

    Projections.Asks.projection().after_commit.(%{work_order_id: ctx.work_order_id})

    assert_received {:work_order_history, ^id}
  end

  defp project(multi, event),
    do: multi |> Projections.Asks.projection().project.(event) |> Multi.to_list()
end
