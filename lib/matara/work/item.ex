defmodule Matara.Work.Item do
  @moduledoc false
  use Matara.Schema
  alias Matara.Access.Scope
  alias Matara.Encryption

  @setup_output_salt "work item setup output"

  schema "work_items" do
    field :approval_epoch, :integer, default: 0
    field :created_at, :utc_datetime_usec, virtual: true
    field :state_changed_at, :utc_datetime_usec, virtual: true
    field :order_id, :binary_id
    field :parent_id, :binary_id
    field :station_id, :binary_id
    field :customer_station_id, :binary_id
    field :title, :string
    field :request, :string
    field :acceptance, :string
    field :profile, :string
    field :attachments, {:array, :map}, default: []
    field :returned_attempt, :integer
    field :transcript_bytes, :integer, default: 0
    field :returned_attachments, {:array, :map}, default: []
    field :state, :string, default: "in_handoff"
    field :attempt, :integer, default: 1
    field :cursor, :integer, default: 0
    field :budget_nano, :integer
    field :own_spend_nano, :integer, default: 0
    field :spent_nano, :integer, default: 0
    field :push_back_count, :integer, default: 0
    field :held_kind, :string
    field :held_detail, :string
    field :hold_baseline, :map, default: %{}
    field :wanted, :map
    field :actual, :map
    field :heard, :map
    field :direct_heartbeat, :boolean, default: false
    field :parked, :map
    field :not_responding, :map
    field :silences, :integer, default: 0
    field :session, :map
    field :setup_output_ciphertext, :string, redact: true
    field :result, :string
    field :commitment, :string
    field :cancelled_children_count, :integer, default: 0
  end

  defguard is_supplier(scope, item)
           when is_struct(scope, Scope) and scope.kind == :runner and
                  scope.subject_id == item.id and scope.station_id == item.station_id

  defguard is_customer(scope, item)
           when is_struct(scope, Scope) and
                  ((scope.kind == :runner and scope.subject_id == item.parent_id and
                      scope.station_id == item.customer_station_id) or
                     (is_nil(item.parent_id) and scope.kind == :person and
                        scope.role in [:owner, :admin, :member]))

  @final_states ["accepted", "cancelled"]
  @ended_run_values ~w(stopped crashed image_incompatible)
  @fields ~w(id order_id parent_id station_id customer_station_id title acceptance profile attachments
             returned_attachments returned_attempt state attempt cursor budget_nano own_spend_nano spent_nano
             held_kind held_detail push_back_count commitment result cancelled_children_count
             heard not_responding silences)a

  def project(item) do
    item
    |> Map.take(@fields)
    |> Map.merge(%{
      current_station_id: current_station_id(item),
      wanted: item.wanted,
      actual: item.actual,
      parked_since: parked_since(item),
      session: item.session
    })
  end

  def project_for_viewer(item, %{kind: :person}),
    do: Map.put(project(item), :setup_output, visible_setup_output(item))

  def project_for_viewer(item, _scope), do: project(item)

  defp visible_setup_output(
         %{state: state, held_kind: "gave_up", session: %{"status" => "gave_up"}} = item
       )
       when state in ["in_handoff", "in_work"],
       do: setup_output(item)

  defp visible_setup_output(_item), do: nil

  defp setup_output(%{setup_output_ciphertext: nil}), do: nil

  defp setup_output(%{setup_output_ciphertext: ciphertext}) do
    case Encryption.decrypt(ciphertext, @setup_output_salt) do
      {:ok, output} -> output
      :error -> nil
    end
  end

  def put_setup_output(item, nil), do: %{item | setup_output_ciphertext: nil}

  def put_setup_output(item, output) do
    if setup_output(item) == output do
      item
    else
      ciphertext = Encryption.encrypt(output, @setup_output_salt)
      %{item | setup_output_ciphertext: ciphertext}
    end
  end

  def current_station_id(%{state: state} = item)
      when state in ["in_handoff", "in_work", "paused"],
      do: item.station_id

  def current_station_id(item), do: item.customer_station_id

  def parked_since(%{parked: %{"run" => run, "since" => since}, wanted: %{"run" => run}} = item) do
    unless final?(item), do: since
  end

  def parked_since(_item), do: nil

  def subscribe_ended(id), do: Phoenix.PubSub.subscribe(Matara.PubSub, ended_topic(id))

  def unsubscribe_ended(id), do: Phoenix.PubSub.unsubscribe(Matara.PubSub, ended_topic(id))

  def notify_ended(id),
    do: Phoenix.PubSub.broadcast(Matara.PubSub, ended_topic(id), {:work_item_ended, id})

  defp ended_topic(id), do: "work-item-ended:#{id}"

  def final_states, do: @final_states
  def final?(item), do: item.state in @final_states

  def ended_run_values, do: @ended_run_values

  def run_ended?(before, after_item) do
    previous = before.actual || %{}
    actual = after_item.actual || %{}

    before.attempt != after_item.attempt or
      Map.get(previous, "run", 0) < Map.get(actual, "run", 0) or
      (previous["value"] not in @ended_run_values and actual["value"] in @ended_run_values)
  end
end
