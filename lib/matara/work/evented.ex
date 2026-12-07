defmodule Matara.Work.Evented do
  @moduledoc false

  import Ecto.Query

  alias Matara.{Accounts, EventStore, Input, Page, Repo, Revisions}
  alias Matara.Access.Scope
  alias Matara.EventStore.Aggregate
  alias Matara.Work.Evented.{Codec, InboxFollower, Partition}
  alias Matara.Work.{Ids, Policy, Views, WorkOrder}
  alias Matara.Work.WorkOrder.{Inbox, InboxWording, Params}

  @inbox_batch 100
  @inbox_read_attempts 3

  def get_work_order(scope, id) do
    with {:ok, id} <- Ids.parse_work_order_id(id),
         %Views.WorkOrder{} = work_order <-
           scope
           |> fetchable_work_orders()
           |> with_root()
           |> where([o], o.id == ^id)
           |> Repo.one() do
      {:ok, work_order}
    else
      _ -> {:error, :not_found}
    end
  end

  def list_work_orders(scope, page) do
    with {:ok, filters} <-
           Input.parse_input(page, [floor_id: :id, order: ~w(asc desc)], [:floor_id, :order]),
         {:ok, page} <-
           scope
           |> listable_work_orders()
           |> with_root()
           |> where_floor(filters[:floor_id])
           |> Page.paginate(:id, page, & &1, Ids.work_order_id_format(), direction(filters)) do
      {:ok, %{page | next_after: page.next_after && to_string(page.next_after)}}
    end
  end

  def list_asks(scope, work_order_id, page) do
    with {:ok, id} <- visible_work_order_id(scope, work_order_id),
         {:ok, page} <-
           scope
           |> listable_asks()
           |> where([ask], ask.work_order_id == ^id)
           |> Page.paginate(:id, page, & &1, Ids.ask_id_format()) do
      {:ok, %{page | next_after: page.next_after && to_string(page.next_after)}}
    end
  end

  defp listable_asks(%Scope{kind: :runner, subject_id: item_id}) do
    case Ids.parse_work_item_id(item_id) do
      {:ok, item_id} -> from ask in Views.Ask, where: ask.work_item_id == ^item_id
      :error -> from(ask in Views.Ask, where: false)
    end
  end

  defp listable_asks(_scope), do: Views.Ask

  defp visible_work_order_id(scope, id) do
    with {:ok, id} <- Ids.parse_work_order_id(id),
         id when not is_nil(id) <-
           Repo.one(
             from work_order in fetchable_work_orders(scope),
               where: work_order.id == ^id,
               select: work_order.id
           ) do
      {:ok, id}
    else
      _ -> {:error, :not_found}
    end
  end

  defp direction(%{order: "desc"}), do: :desc
  defp direction(_filters), do: :asc

  defp fetchable_work_orders(%Scope{kind: :runner, subject_id: item_id}) do
    case Ids.parse_work_item_id(item_id) do
      {:ok, item_id} ->
        own = from item in Views.WorkItem, where: item.id == ^item_id, select: item.work_order_id
        from work_order in Views.WorkOrder, where: work_order.id in subquery(own)

      :error ->
        none()
    end
  end

  defp fetchable_work_orders(scope), do: listable_work_orders(scope)

  defp listable_work_orders(%Scope{kind: :person}), do: Views.WorkOrder

  defp listable_work_orders(%Scope{kind: :runner, subject_id: item_id}) do
    case Ids.parse_work_item_id(item_id) do
      {:ok, item_id} ->
        from work_order in Views.WorkOrder, where: work_order.root_work_item_id == ^item_id

      :error ->
        none()
    end
  end

  defp listable_work_orders(_scope), do: none()

  defp none, do: from(work_order in Views.WorkOrder, where: false)

  defp with_root(query) do
    from work_order in query,
      left_join: root in assoc(work_order, :root_work_item),
      preload: [root_work_item: root]
  end

  defp where_floor(query, nil), do: query
  defp where_floor(query, floor_id), do: where(query, [o], o.floor_id == ^floor_id)

  def submit_work_order(scope, attrs, opts \\ []) do
    with :ok <- Policy.authorize(scope, :submit_work_order),
         {:ok, params} <- Params.submit_work_order(attrs),
         {:ok, params} <- resolve_customer(scope, params),
         {:ok, params} <- freeze_revision(scope, params) do
      params =
        Map.merge(params, %{
          root_work_item_id: Ids.new_work_item_id(),
          submitted_by_user_id: scope.subject_id
        })

      execute(Ids.new_work_order_id(), &WorkOrder.submit_work_order(&1, params), opts)
    end
  end

  def commit_work_item(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.commit_work_item(attrs),
         {:ok, params} <- authorize_work_item(scope, :commit, work_item_id, params),
         do: execute(params.work_order_id, &WorkOrder.commit_work_item(&1, params), opts)
  end

  def push_back_work_item(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.push_back_work_item(attrs),
         {:ok, params} <- authorize_work_item(scope, :push_back, work_item_id, params),
         do: execute(params.work_order_id, &WorkOrder.push_back_work_item(&1, params), opts)
  end

  def amend_work_item(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.amend_work_item(attrs),
         {:ok, params} <- authorize_work_item(scope, :amend, work_item_id, params) do
      params = Map.put(params, :amended_by_user_id, Policy.user_id(scope))
      execute(params.work_order_id, &WorkOrder.amend_work_item(&1, params), opts)
    end
  end

  def return_work_item(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.return_work_item(attrs),
         {:ok, params} <- authorize_work_item(scope, :return, work_item_id, params),
         do: execute(params.work_order_id, &WorkOrder.return_work_item(&1, params), opts)
  end

  def accept_work_item(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.accept_work_item(attrs),
         {:ok, params} <- authorize_work_item(scope, :accept, work_item_id, params) do
      params = Map.put(params, :accepted_by_user_id, Policy.user_id(scope))
      execute(params.work_order_id, &WorkOrder.accept_work_item(&1, params), opts)
    end
  end

  def reject_work_item(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.reject_work_item(attrs),
         {:ok, params} <- authorize_work_item(scope, :reject, work_item_id, params) do
      params = Map.put(params, :rejected_by_user_id, Policy.user_id(scope))
      execute(params.work_order_id, &WorkOrder.reject_work_item(&1, params), opts)
    end
  end

  def create_child_work_item(scope, parent_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.create_child_work_item(attrs),
         {:ok, parent, revision} <- find_work_item(scope, parent_id),
         :ok <- Policy.authorize(scope, :create_child, parent),
         {:ok, station_id} <-
           Revisions.find_station_id_for_handoff(revision.id, parent.station_id, target(params)),
         {:ok, profile} <- Revisions.select_profile(revision.id, station_id, params.profile) do
      params =
        params
        |> Map.drop([:supplier, :supplying_station_id])
        |> Map.merge(%{
          work_item_id: parent.id,
          work_order_id: parent.work_order_id,
          child_work_item_id: Ids.new_work_item_id(),
          station_id: station_id,
          profile: profile
        })

      execute(params.work_order_id, &WorkOrder.create_child_work_item(&1, params), opts)
    end
  end

  def cancel_work_item(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.cancel_work_item(attrs),
         {:ok, params} <- authorize_work_item(scope, :cancel, work_item_id, params) do
      params = Map.put(params, :cancelled_by_user_id, Policy.user_id(scope))
      execute(params.work_order_id, &WorkOrder.cancel_work_item(&1, params), opts)
    end
  end

  def report_spend(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.report_spend(attrs),
         {:ok, params} <- authorize_work_item(scope, :report_spend, work_item_id, params),
         do: execute(params.work_order_id, &WorkOrder.report_spend(&1, params), opts)
  end

  def change_budget(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.change_budget(attrs),
         {:ok, params} <- authorize_work_item(scope, :change_budget, work_item_id, params),
         :ok <- Policy.authorize_budget_change(scope, params.delta_nano) do
      params = Map.put(params, :changed_by_user_id, Policy.user_id(scope))
      execute(params.work_order_id, &WorkOrder.change_budget(&1, params), opts)
    end
  end

  def ask(scope, work_item_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.ask(attrs),
         {:ok, item, _revision} <- find_work_item(scope, work_item_id),
         {:ok, ask_to} <- Policy.ask_to(scope, item) do
      params =
        Map.merge(params, %{
          work_item_id: item.id,
          work_order_id: item.work_order_id,
          ask_id: Ids.new_ask_id(),
          ask_to: ask_to
        })

      execute(params.work_order_id, &WorkOrder.ask(&1, params), opts)
    end
  end

  def answer_ask(scope, ask_id, attrs, opts \\ []) do
    with {:ok, params} <- Params.answer_ask(attrs),
         {:ok, ask} <- find_ask(ask_id),
         :ok <- Policy.authorize(scope, :answer, ask) do
      params =
        Map.merge(params, %{ask_id: ask.id, answered_by_user_id: Policy.user_id(scope)})

      execute(ask.work_order_id, &WorkOrder.answer_ask(&1, params), opts)
    end
  end

  def read_inbox(scope, work_item_id) do
    with {:ok, params} <- authorize_work_item(scope, :read_inbox, work_item_id, %{}),
         do: read_inbox_of(params.work_order_id, params.work_item_id, @inbox_read_attempts)
  end

  defp read_inbox_of(work_order_id, work_item_id, attempts) do
    stream_name = to_string(work_order_id)
    {inbox, version} = EventStore.rebuild(stream_name, inbox(work_item_id))
    {entries, pending, events} = Inbox.read(inbox, @inbox_batch)

    case append(stream_name, version, events) do
      :ok ->
        paused? = Inbox.state(inbox) == :paused
        {:ok, InboxWording.read(entries, pending, paused?, actor_names(entries))}

      {:error, :wrong_expected_version} when attempts > 1 ->
        read_inbox_of(work_order_id, work_item_id, attempts - 1)

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp append(_stream_name, _version, []), do: :ok

  defp append(stream_name, version, events) do
    with {:ok, _version} <-
           EventStore.append(stream_name, version, Enum.map(events, &Codec.encode/1),
             partition_id: Partition.id(),
             stream_type: "work_order"
           ),
         do: :ok
  end

  defp actor_names(entries) do
    actors = entries |> Enum.map(& &1.actor) |> Enum.uniq()
    station_ids = for {:station, id} <- actors, do: id

    stations =
      Repo.all(
        from station in Revisions.stations(),
          where: station.id in ^station_ids,
          select: {{:station, station.id}, station.name}
      )

    users = for {:user, id} = actor <- actors, do: {actor, Accounts.get_user_email!(id)}
    Map.new(stations ++ users)
  end

  def follow_inbox(scope, work_item_id) do
    with {:ok, params} <- authorize_work_item(scope, :read_inbox, work_item_id, %{}) do
      stream_name = to_string(params.work_order_id)
      item_id = params.work_item_id
      subscription = "work_item_inbox:#{item_id}"

      InboxFollower.start_link(
        owner: self(),
        subscribe: fn ->
          EventStore.subscribe(subscription, Partition.id(), stream: stream_name)
        end,
        rebuild: fn -> EventStore.rebuild(stream_name, inbox(item_id)) end,
        ack: fn version -> EventStore.ack(subscription, Partition.id(), version) end,
        decode: &Codec.decode/1
      )
    end
  end

  defp inbox(work_item_id) do
    %Aggregate{
      initial: Inbox.new(work_item_id),
      apply: &Inbox.apply_event/2,
      encode: &Codec.encode/1,
      decode: &Codec.decode/1
    }
  end

  defp find_ask(ask_id) do
    with {:ok, id} <- Ids.parse_ask_id(ask_id),
         %Views.Ask{} = ask <- Repo.get(Views.Ask, id) do
      {:ok, ask}
    else
      _ -> {:error, :not_found}
    end
  end

  defp target(%{supplier: name}) when is_binary(name), do: {:name, name}
  defp target(%{supplying_station_id: id}), do: {:id, id}

  defp authorize_work_item(scope, action, work_item_id, params) do
    with {:ok, found, revision} <- find_work_item(scope, work_item_id),
         :ok <- Policy.authorize(scope, action, found) do
      {:ok,
       Map.merge(params, %{
         work_item_id: found.id,
         work_order_id: found.work_order_id,
         handoff_rounds: revision.handoff_rounds
       })}
    end
  end

  defp find_work_item(scope, work_item_id) do
    with {:ok, id} <- Ids.parse_work_item_id(work_item_id),
         %{} = found <-
           Repo.one(
             from item in Views.WorkItem,
               join: work_order in Views.WorkOrder,
               on: work_order.id == item.work_order_id,
               where: item.id == ^id,
               select: %{
                 id: item.id,
                 work_order_id: item.work_order_id,
                 parent_id: item.parent_id,
                 station_id: item.station_id,
                 customer_station_id: item.customer_station_id,
                 revision_id: work_order.revision_id
               }
           ),
         {:ok, revision} <- Revisions.get_revision(scope, found.revision_id) do
      {:ok, found, revision}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :not_found}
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
      work_order(id),
      action,
      Keyword.merge(opts,
        partition_id: Partition.id(),
        stream_type: "work_order",
        projections: [
          &Views.WorkOrder.project/2,
          &Views.WorkItem.project/2,
          &Views.Ask.project/2
        ]
      )
    )
  end

  defp work_order(id) do
    %Aggregate{
      initial: %WorkOrder{id: id},
      apply: &WorkOrder.apply_event/2,
      encode: &Codec.encode/1,
      decode: &Codec.decode/1
    }
  end
end
