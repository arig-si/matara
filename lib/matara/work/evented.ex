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
  alias Matara.EventStore.Aggregate
  alias Matara.Work.Evented.{Codec, Partition}
  alias Matara.Work.{Ids, WorkOrder}
  alias Matara.Work.WorkOrder.Params

  def submit_work_order(scope, attrs, opts \\ []) do
    with :ok <- authorize(scope, :submit_work_order),
         {:ok, params} <- Params.submit_work_order(attrs),
         {:ok, params} <- resolve_customer(scope, params),
         {:ok, params} <- freeze_revision(scope, params) do
      params =
        Map.merge(params, %{
          work_order_id: Ids.new_work_order_id(),
          root_work_item_id: Ids.new_work_item_id(),
          submitted_by_user_id: scope.subject_id
        })

      execute(params.work_order_id, &WorkOrder.submit_work_order(&1, params, opts), opts)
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

  defp execute(id, action, opts) do
    EventStore.execute(
      to_string(id),
      work_order(),
      action,
      Keyword.merge(opts, partition_id: Partition.id(), stream_type: "work_order")
    )
  end

  defp work_order do
    %Aggregate{
      initial: %WorkOrder{},
      apply: &WorkOrder.apply_event/2,
      encode: &Codec.encode/1,
      decode: &Codec.decode/1
    }
  end

  defp authorize(scope, :submit_work_order) when is_member(scope), do: :ok
  defp authorize(_scope, _action), do: {:error, :forbidden}
end
