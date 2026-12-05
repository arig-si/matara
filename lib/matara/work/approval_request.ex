defmodule Matara.Work.ApprovalRequest do
  @moduledoc false
  use Matara.Schema

  import Ecto.Query

  @actions ~w(allow_once reject allow_for_work_item)

  schema "approval_requests" do
    field :item_id, :binary_id
    field :runner_session_id, :binary_id
    field :request_id, :binary_id
    field :attempt, :integer
    field :run, :integer
    field :tool_name, :string
    field :title, :string
    field :arguments_json, :string
    field :reason, :string
    field :offered_actions, {:array, :string}
    field :state, :string, default: "waiting"
    field :raised_at, :utc_datetime_usec
    field :action, :string
    field :answered_by_id, :binary_id
    field :answered_at, :utc_datetime_usec
    field :closed_at, :utc_datetime_usec
    field :close_reason, :string
  end

  @payload_fields [:tool_name, :title, :reason, :offered_actions]
  @fields [
            :id,
            :attempt,
            :run,
            :state,
            :raised_at,
            :action,
            :answered_by_id,
            :answered_at,
            :closed_at,
            :close_reason
          ] ++ @payload_fields

  def waiting, do: from(request in __MODULE__, where: request.state == "waiting")

  def normalize_actions(actions) when is_list(actions) do
    normalized = Enum.filter(@actions, &(&1 in actions))

    if length(normalized) == length(actions) and length(normalized) >= 2 and
         "reject" in normalized,
       do: {:ok, normalized},
       else: invalid_actions()
  end

  def normalize_actions(_actions), do: invalid_actions()

  defp invalid_actions do
    Matara.Input.invalid_input(
      :offered_actions,
      "must contain reject and at least one of allow_once or allow_for_work_item, without duplicates or other actions"
    )
  end

  def same_payload?(request, fields, arguments) do
    Map.take(request, @payload_fields) == Map.take(fields, @payload_fields) and
      JSON.decode!(request.arguments_json) == arguments
  end

  def project(request, item, station_name) do
    request
    |> Map.take(@fields)
    |> Map.merge(%{
      work_item_id: request.item_id,
      work_order_id: item.order_id,
      station_id: item.station_id,
      station_name: station_name,
      arguments: JSON.decode!(request.arguments_json)
    })
  end
end
