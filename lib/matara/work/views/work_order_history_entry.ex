defmodule Matara.Work.Views.WorkOrderHistoryEntry do
  @moduledoc false
  use Matara.Schema, :view
  use Matara.OpenApi

  alias Matara.Work.Text
  alias Matara.Work.WorkItemState

  @kinds ~w(submitted created committed pushed_back amended returned accepted rejected
            cancelled paused resumed budget_changed worker_assigned worker_started
            worker_gone ask_asked ask_answered ask_closed blocker_raised blocker_cleared repository_created)

  def kinds, do: @kinds

  @primary_key {:seq, :id, autogenerate: true}
  schema "work_order_history_entries" do
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix(), type: :uuid
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :at, :utc_datetime_usec
    field :kind, :string
    field :actor, :map
    field :from_state, :string
    field :to_state, :string
    field :detail, :map, default: %{}
    belongs_to :ask_text, Text, type: Ecto.UUID
    belongs_to :answer_text, Text, type: Ecto.UUID
    belongs_to :reason_text, Text, type: Ecto.UUID
    belongs_to :reasons_text, Text, type: Ecto.UUID
    belongs_to :reply_text, Text, type: Ecto.UUID
    belongs_to :request_text, Text, type: Ecto.UUID
    belongs_to :acceptance_text, Text, type: Ecto.UUID
    belongs_to :result_text, Text, type: Ecto.UUID
    belongs_to :understanding_text, Text, type: Ecto.UUID

    field :target_station_id, Ecto.UUID, virtual: true
    field :attempt, :integer, virtual: true
  end

  @state nullable(enum(Enum.map(WorkItemState.values(), &to_string/1)))

  history_entry_properties(@kinds)

  open_api_property(key: :target_station_id, schema: nullable(uuid()))
  open_api_property(key: :from_state, schema: @state)
  open_api_property(key: :to_state, schema: @state)
  open_api_property(key: :attempt, schema: integer(1))

  for {key, text} <- [
        ask_text: :ask_text,
        answer: :answer_text,
        reason: :reason_text,
        reasons: :reasons_text,
        reply: :reply_text,
        request: :request_text,
        acceptance: :acceptance_text,
        result: :result_text,
        understanding: :understanding_text
      ] do
    open_api_property(key: key, schema: nullable(text(20_000)), source: [text, :body])
  end

  open_api_property(key: :detail, schema: free_object())

  @fields ~w(seq at kind actor work_order_id work_item_id target_station_id from_state to_state
             attempt ask_text answer reason reasons reply request acceptance result understanding
             detail)a

  open_api_schema(
    title: "WorkOrderHistoryEntry",
    description: "An entry in a Work Order's history.",
    properties: @fields,
    required: @fields
  )

  def derive(%__MODULE__{detail: detail} = entry) do
    %{
      entry
      | target_station_id: detail["target_station_id"] || detail["station_id"],
        attempt: detail["attempt"] || 1,
        detail: with_files(detail)
    }
  end

  defp with_files(%{"attachments" => attachments} = detail) do
    files =
      Enum.map(attachments ++ Map.get(detail, "bundles", []), fn
        %{"file_sha256" => sha256} = attachment when is_binary(sha256) ->
          %{label: attachment["label"], url: nil, file: %{sha256: sha256}}

        attachment ->
          %{label: attachment["label"], url: attachment["url"], file: nil}
      end)

    detail |> Map.delete("bundles") |> Map.put("attachments", files)
  end

  defp with_files(detail), do: detail
end
