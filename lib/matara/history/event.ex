defmodule Matara.History.Event do
  @moduledoc false
  use Matara.Schema

  @kinds ~w(submitted created returned accepted rejected paused resumed budget_changed
            work_order_changed spend_reported profile_changed question_asked question_answered
            question_closed cursor_moved repository_created pushed_back committed amended
            cancelled wanted_changed actual_changed session_changed retried not_responding
            approval_request_raised approval_request_answered approval_request_closed
            approval_untranslatable)

  schema "history_events" do
    field :seq, :integer
    field :order_id, :binary_id
    field :item_id, :binary_id
    field :at, :utc_datetime_usec
    field :kind, :string
    field :actor, :map
    field :target_station_id, :binary_id
    field :from_state, :string
    field :to_state, :string
    field :attempt, :integer
    field :detail, :map
  end

  def kinds, do: @kinds

  def project(event) do
    event
    |> Map.take([
      :id,
      :seq,
      :at,
      :kind,
      :actor,
      :target_station_id,
      :from_state,
      :to_state,
      :attempt,
      :detail
    ])
    |> Map.merge(%{work_order_id: event.order_id, work_item_id: event.item_id})
  end
end
