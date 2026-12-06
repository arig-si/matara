defmodule Matara.Work.Evented do
  @moduledoc """
  Entry points of the event-sourced Work context. An entry point first does
  what it needs from other contexts, each in its own transaction, then reads
  the Work Order's stream, calls the action and appends its events at the
  version it read. A concurrent append makes it return
  `{:error, :wrong_expected_version}`.
  """

  import Matara.Access.Scope, only: [is_member: 1]

  alias Matara.{Accounts, EventStore, Input, Repo, Revisions}
  alias Matara.Work.Evented.Codec
  alias Matara.Work.WorkOrder
  alias Matara.Work.WorkOrder.Params

  @partition "work"

  def submit_work_order(scope, attrs) do
    with :ok <- authorize(scope, :submit_work_order),
         {:ok, params} <- Params.submit_work_order(attrs),
         {:ok, params} <- resolve_customer(scope, params),
         {:ok, params} <- freeze_revision(scope, params) do
      id = TypeID.new("wo")

      opts = [
        work_order_id: id,
        root_work_item_id: TypeID.new("wi"),
        submitted_by_user_id: scope.subject_id
      ]

      execute(id, &WorkOrder.submit_work_order(&1, params, opts))
    end
  end

  defp resolve_customer(scope, %{customer_email: email} = params) when is_binary(email) do
    case Accounts.get_person_by_email(scope, email) do
      {:ok, person} ->
        {:ok, %{Map.delete(params, :customer_email) | customer_id: person.id}}

      {:error, :not_found} ->
        Input.invalid_input(:customer_email, "must identify a visible person")
    end
  end

  defp resolve_customer(scope, %{customer_id: id} = params) when is_binary(id) do
    case Accounts.get_person(scope, id) do
      {:ok, _person} -> {:ok, Map.delete(params, :customer_email)}
      {:error, :not_found} -> Input.invalid_input(:customer_id, "must identify a visible person")
    end
  end

  defp resolve_customer(_scope, params), do: {:ok, Map.delete(params, :customer_email)}

  defp freeze_revision(scope, params) do
    Repo.transact(fn ->
      with {:ok, %{floor_id: floor_id, revision_id: revision_id, station_id: station_id}} <-
             Revisions.freeze_for_order(scope, params.floor_id, params.revision_id),
           :ok <- Revisions.check_extension_references(revision_id),
           :ok <- Revisions.check_secret_references(floor_id, revision_id),
           {:ok, profile} <- Revisions.select_profile(revision_id, station_id, params.profile) do
        {:ok,
         params
         |> Map.merge(%{floor_id: floor_id, revision_id: revision_id, profile: profile})
         |> Map.put(:station_id, station_id)}
      end
    end)
  end

  defp execute(id, action) do
    stream_name = to_string(id)
    {work_order, version} = load(stream_name)

    with {:ok, events} <- action.(work_order),
         {:ok, partition_id} <- EventStore.create_partition(@partition),
         {:ok, _version} <-
           EventStore.append(stream_name, version, Enum.map(events, &Codec.encode/1),
             partition_id: partition_id,
             stream_type: "work_order"
           ) do
      {:ok, Enum.reduce(events, work_order, &WorkOrder.apply_event(&2, &1))}
    end
  end

  defp load(stream_name) do
    stream_name
    |> EventStore.stream()
    |> Enum.reduce({%WorkOrder{}, 0}, fn recorded, {work_order, _version} ->
      {WorkOrder.apply_event(work_order, Codec.decode(recorded)), recorded.event_number}
    end)
  end

  defp authorize(scope, :submit_work_order) when is_member(scope), do: :ok
  defp authorize(_scope, _action), do: {:error, :forbidden}
end
