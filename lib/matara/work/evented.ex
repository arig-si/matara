defmodule Matara.Work.Evented do
  @moduledoc """
  Entry points of the event-sourced Work context. Each one resolves what it
  needs from other contexts, rebuilds the Work Order from its stream, calls the
  action and appends the new events at the version it read.
  """

  import Matara.Access.Scope, only: [is_member: 1]

  alias Matara.{EventStore, Input, Repo, Revisions}
  alias Matara.Work.Events.Codec
  alias Matara.Work.WorkOrder

  @partition "work"

  def submit_work_order(scope, attrs) do
    with :ok <- authorize(scope, :submit_work_order),
         {:ok, values} <-
           Input.parse_input(
             attrs,
             [
               floor_id: :id,
               revision_id: :id,
               customer_email: {:nonempty_string, 160},
               profile: :string
             ],
             [:revision_id, :customer_email, :profile]
           ),
         {:ok, params} <- resolve_customer(scope, attrs, values[:customer_email]) do
      work_order_id = new_id("wo")

      Repo.transaction(fn ->
        with {:ok, frozen} <-
               Revisions.freeze_for_order(scope, values.floor_id, values[:revision_id]),
             :ok <- Revisions.check_extension_references(frozen.revision_id),
             :ok <- Revisions.check_secret_references(frozen.floor_id, frozen.revision_id),
             {:ok, profile} <-
               Revisions.select_profile(frozen.revision_id, frozen.station_id, values[:profile]),
             {work_order, version} = load(work_order_id),
             {:ok, events} <-
               WorkOrder.submit_work_order(work_order, params,
                 work_order_id: work_order_id,
                 root_work_item_id: new_id("wi"),
                 floor_id: frozen.floor_id,
                 revision_id: frozen.revision_id,
                 station_id: frozen.station_id,
                 profile: profile,
                 submitted_by_user_id: scope.subject_id
               ),
             {:ok, _version} <- append(work_order_id, version, events) do
          Enum.reduce(events, work_order, &WorkOrder.apply_event(&2, &1))
        else
          {:error, reason} -> Repo.rollback(reason)
        end
      end)
    end
  end

  defp load(stream_name) do
    stream_name
    |> EventStore.stream()
    |> Enum.reduce({%WorkOrder{}, 0}, fn recorded, {work_order, _version} ->
      {WorkOrder.apply_event(work_order, Codec.decode(recorded)), recorded.event_number}
    end)
  end

  defp append(stream_name, version, events) do
    with {:ok, partition_id} <- EventStore.create_partition(@partition) do
      EventStore.append(stream_name, version, Enum.map(events, &Codec.encode/1),
        partition_id: partition_id,
        stream_type: "work_order"
      )
    end
  end

  defp resolve_customer(scope, attrs, email) do
    params = Map.take(attrs, ~w(title request acceptance budget_nano customer_id due_on))

    cond do
      is_nil(email) ->
        {:ok, params}

      not is_nil(attrs["customer_id"]) ->
        Input.invalid_input(:customer_email, "give either customer_email or customer_id")

      true ->
        case Matara.Accounts.get_person_by_email(scope, email) do
          {:ok, person} ->
            {:ok, Map.put(params, "customer_id", person.id)}

          {:error, :not_found} ->
            Input.invalid_input(:customer_email, "must identify a visible person")
        end
    end
  end

  defp new_id(prefix), do: prefix |> TypeID.new() |> TypeID.to_string()

  defp authorize(scope, :submit_work_order) when is_member(scope), do: :ok
  defp authorize(_scope, _action), do: {:error, :forbidden}
end
