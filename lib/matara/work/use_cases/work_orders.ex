defmodule Matara.Work.UseCases.WorkOrders do
  @moduledoc """
  Submits a Work Order, and appends the commands of every slice to the stream
  of its `Matara.Work.WorkOrder` aggregate. A member may submit one.
  """

  import Matara.Access.Scope, only: [is_member: 1]

  alias Matara.{Accounts, EventStore, Input, Repo, Revisions}
  alias Matara.EventStore.Aggregate
  alias Matara.Work.{Attachments, Codec, Ids, Partition, Text, Views, WorkOrder}
  alias Matara.Work.WorkOrder.Params

  def submit_work_order(scope, attrs, opts \\ []) do
    with :ok <- authorize(scope, :submit_work_order),
         {:ok, params} <- Params.submit_work_order(attrs),
         {:ok, params} <- resolve_customer(scope, params),
         {:ok, params} <- freeze_revision(scope, params, Map.get(attrs, "attachments", [])) do
      id = Ids.new_work_order_id()

      {params, texts} =
        params
        |> Map.merge(%{
          root_work_item_id: Ids.new_work_item_id(),
          submitted_by_user_id: scope.subject_id
        })
        |> Text.refer(id, [:request, :acceptance])

      append(id, &WorkOrder.submit_work_order(&1, params), texts, opts)
    end
  end

  def append(id, action, texts, opts) do
    opts =
      Keyword.merge(opts,
        partition_id: Partition.id(),
        stream_type: "work_order",
        attempts: 3,
        projections: [
          &Text.insert(&1, &2, texts),
          &Views.WorkOrder.project/2,
          &Views.WorkItem.project/2,
          &Views.WorkItemAttachment.project/2,
          &Views.Ask.project/2
        ]
      )

    EventStore.execute(to_string(id), work_order(id), action, opts)
  end

  defp work_order(id) do
    %Aggregate{
      initial: %WorkOrder{id: id},
      apply: &WorkOrder.apply_event/2,
      encode: &Codec.encode/1,
      decode: &Codec.decode/1
    }
  end

  defp resolve_customer(scope, %{customer_email: email} = params) when is_binary(email) do
    case Accounts.get_person_by_email(scope, email) do
      {:ok, person} ->
        {:ok, %{Map.delete(params, :customer_email) | customer_id: person.id}}

      {:error, :not_found} ->
        Input.invalid_input(:customer_email, "must identify a visible person")
    end
  end

  defp resolve_customer(_scope, %{customer_id: id} = params) when is_binary(id) do
    if Accounts.person_exists?(id),
      do: {:ok, Map.delete(params, :customer_email)},
      else: Input.invalid_input(:customer_id, "must identify a person")
  end

  defp resolve_customer(_scope, params), do: {:ok, Map.delete(params, :customer_email)}

  defp freeze_revision(scope, params, entries) do
    Repo.transact(fn ->
      with {:ok, %{floor_id: floor_id, revision_id: revision_id, station_id: station_id}} <-
             Revisions.freeze_for_order(scope, params.floor_id, params.revision_id),
           :ok <- Revisions.check_extension_references(revision_id),
           :ok <- Revisions.check_secret_references(floor_id, revision_id),
           {:ok, profile} <- Revisions.select_profile(revision_id, station_id, params.profile),
           {:ok, attachments} <- Attachments.floor_references(floor_id, entries) do
        {:ok,
         params
         |> Map.merge(%{
           floor_id: floor_id,
           revision_id: revision_id,
           profile: profile,
           attachments: attachments
         })
         |> Map.put(:station_id, station_id)}
      end
    end)
  end

  defp authorize(scope, :submit_work_order) when is_member(scope), do: :ok
  defp authorize(_scope, _action), do: {:error, :forbidden}
end
