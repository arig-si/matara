defmodule Matara.CrossContext do
  @moduledoc false
  alias Matara.Access.AccessToken
  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Access.Tokens
  alias Matara.Accounts
  alias Matara.Floors
  alias Matara.Floors.Floor
  alias Matara.Input
  alias Matara.Repo
  alias Matara.Repositories
  alias Matara.Revisions
  alias Matara.Runtime
  alias Matara.Work
  alias Matara.WorkbenchProviders

  def list_floor_rows(scope, limit) do
    with {:ok, %{data: floors, more?: more?}} <- Floors.list_floors_by_name(scope, limit),
         floor_ids = Enum.map(floors, & &1.id),
         {:ok, stats} <- Work.floor_work_order_stats(scope, floor_ids, approval_waits(scope)) do
      default_ids = default_revision_ids(floors)
      revision_counts = Revisions.revision_counts(floor_ids)
      numbers = Revisions.revision_numbers(default_ids)
      stations = Revisions.station_counts(default_ids)
      no_stats = %{open: 0, needs_you: 0, last_submitted_at: nil}

      rows =
        for floor <- floors do
          floor
          |> Map.merge(Map.get(stats, floor.id, no_stats))
          |> Map.merge(%{
            default_revision_number: numbers[floor.default_revision_id],
            revision_count: Map.get(revision_counts, floor.id, 0),
            station_count: Map.get(stations, floor.default_revision_id, 0)
          })
        end

      {:ok, %{data: rows, more?: more?}}
    end
  end

  def floor_overview(scope, %Floor{} = floor) do
    with {:ok, stats} <- Work.floor_work_order_stats(scope, [floor.id], approval_waits(scope)) do
      default_ids = default_revision_ids([floor])
      numbers = Revisions.revision_numbers(default_ids)

      {:ok,
       %{
         id: floor.id,
         name: floor.name,
         default_revision_id: floor.default_revision_id,
         default_revision_number: numbers[floor.default_revision_id],
         open: get_in(stats, [floor.id, :open]) || 0,
         needs_you: get_in(stats, [floor.id, :needs_you]) || 0,
         revision_count: Map.get(Revisions.revision_counts([floor.id]), floor.id, 0),
         station_count:
           Map.get(Revisions.station_counts(default_ids), floor.default_revision_id, 0)
       }}
    end
  end

  defp default_revision_ids(floors),
    do: for(%{default_revision_id: id} when not is_nil(id) <- floors, do: id)

  def create_floor(scope, attrs) do
    transact_change(fn ->
      with {:ok, floor} <- Floors.create_floor(scope, attrs),
           {:ok, revision} <- Revisions.create_first_revision(scope, floor) do
        Floors.update_floor(scope, floor, %{default_revision_id: revision.id})
      end
    end)
  end

  def update_floor(scope, %Floor{} = floor, attrs) do
    transact_change(fn ->
      with {:ok, floor} <- Floors.update_floor(scope, floor, attrs),
           :ok <- check_default_selection(floor, attrs) do
        {:ok, floor}
      end
    end)
  end

  defp check_default_selection(floor, attrs) do
    if Map.has_key?(attrs, "default_revision_id") or Map.has_key?(attrs, :default_revision_id) do
      case Revisions.find_top_root_station_id(floor.default_revision_id) do
        {:ok, _station_id} ->
          :ok

        {:error, :conflict} ->
          Input.refuse(
            floor,
            :default_revision_id,
            "has a group without a Root Station",
            validation: :root_stations
          )
      end
    else
      :ok
    end
  end

  def delete_floor(scope, %Floor{} = floor) do
    transact_change(fn ->
      with {:ok, floor} <- Floors.delete_floor(scope, floor) do
        if Work.floor_has_work_orders?(floor.id),
          do: Input.refuse(floor, :work_orders, "are still associated with this entry"),
          else: {:ok, floor}
      end
    end)
  end

  def hard_delete_floor(scope, id) do
    with true <- Floors.floor_deleted?(id) || {:error, :not_found},
         :ok <- Revisions.delete_floor_skills(scope, id) do
      Floors.hard_delete_floor(scope, id)
    end
  end

  def list_floor_files(scope, floor_id, page),
    do: Floors.list_files(scope, floor_id, page, Work.attached_files(scope))

  def get_floor_file(scope, floor_id, sha256),
    do: Floors.get_file(scope, floor_id, sha256, Work.attached_files(scope))

  def create_repository(scope, work_item_id, attrs) do
    with {:ok, work_order} <- Work.authorize_repository_creation(scope, work_item_id),
         {:ok, repository} <-
           Repositories.create_repository(
             work_order,
             attrs,
             &Work.record_repository_created(work_order, &1)
           ) do
      Work.notify_repository_created(work_order)
      {:ok, repository}
    end
  end

  def list_repositories(scope, work_order_id, page) do
    with {:ok, work_order} <-
           Work.authorize_repository_access(scope, :list_repositories, work_order_id),
         do: Repositories.list_repositories(work_order.work_order_id, page)
  end

  def access_repository(scope, work_order_id, name, service) do
    action = if service == "upload-pack", do: :fetch_repository, else: :push_repository

    with {:ok, work_order} <- Work.authorize_repository_access(scope, action, work_order_id),
         do: Repositories.fetch_repository(work_order.work_order_id, name)
  end

  def list_screen_orders(scope, limit) do
    with {:ok, page} <- Work.list_screen_work_orders(scope, limit, approval_waits(scope)) do
      {:ok, %{page | data: Enum.map(page.data, &rename_other_waits/1)}}
    end
  end

  def list_history(scope, order_id, page) do
    other = %{
      entries: Runtime.approval_history_entries(),
      kinds: Runtime.approval_history_kinds()
    }

    with {:ok, page} <- Work.list_history(scope, order_id, page, other),
         do: {:ok, %{page | data: with_actor_names(page.data)}}
  end

  defp with_actor_names(entries) do
    stations = Revisions.station_names(actor_ids(entries, "station"))
    users = Accounts.user_emails(actor_ids(entries, "user"))

    for %{actor: actor} = entry <- entries,
        do: %{entry | actor: Map.put(actor, "name", actor_name(actor, stations, users))}
  end

  defp actor_ids(entries, kind),
    do: for(%{actor: %{"kind" => ^kind, "id" => id}} <- entries, uniq: true, do: id)

  defp actor_name(%{"kind" => "station", "id" => id}, stations, _users),
    do: Map.get(stations, id, "[a deleted station]")

  defp actor_name(%{"kind" => "user", "id" => id}, _stations, users),
    do: Map.get(users, id, "[a deleted user]")

  defp actor_name(%{"kind" => "system"}, _stations, _users), do: "Matara"

  def history_kinds, do: Work.history_kinds() ++ Runtime.approval_history_kinds()

  def subscribe_history(scope, order_id) do
    with :ok <- Work.subscribe_history(scope, order_id),
         do: Runtime.subscribe_approval_history(order_id)
  end

  def unsubscribe_history(order_id) do
    Work.unsubscribe_history(order_id)
    Runtime.unsubscribe_approval_history(order_id)
  end

  def subscribe_orders do
    with :ok <- Work.subscribe_work_orders(), do: Runtime.subscribe_approval_work_orders()
  end

  def needs_you_order_count(scope),
    do: Work.needs_you_work_order_count(scope, approval_waits(scope))

  defp approval_waits(scope), do: Runtime.approvals_waiting_by_work_order(scope)

  defp rename_other_waits(row) do
    {count, row} = Map.pop(row, :other_wait_count)
    Map.put(row, :approval_count, count)
  end

  def act_on_item(scope, item_id, "retry", attrs) do
    with {:ok, work_order, version} <- Runtime.retry_runner(scope, item_id, attrs),
         :ok <- Work.await_blockers(work_order.id, version),
         do: Work.acted_work_item(item_id)
  end

  def act_on_item(scope, item_id, action, attrs), do: Work.act(scope, item_id, action, attrs)

  def list_items(scope, order_id, page) do
    with {:ok, page} <- Work.list_work_items(scope, order_id, page),
         do: {:ok, %{page | data: with_runs(page.data)}}
  end

  def get_item!(scope, id) do
    [item] = with_runs([Work.get_work_item!(scope, id)])
    item
  end

  def list_troubled_items(scope, order_id, page) do
    with {:ok, page} <-
           Work.list_troubled_work_items(scope, order_id, page, Runtime.troubled_work_item_ids()) do
      runs = page.data |> Enum.map(& &1.id) |> Runtime.current_runs()
      {:ok, %{page | data: Enum.map(page.data, &Map.put(&1, :run, runs[&1.id]))}}
    end
  end

  defp with_runs(items) do
    ids = Enum.map(items, & &1.id)
    runs = Runtime.current_runs(ids)
    waiting = Runtime.approval_waiting_work_item_ids(ids)

    for item <- items,
        do: %{item: item, run: runs[item.id], approval_waiting: MapSet.member?(waiting, item.id)}
  end

  def authenticate_token(raw) do
    with {:ok, token} <- fetch_raw_token(raw) do
      case Accounts.authenticate_runtime_token(token) do
        {:ok, _scope} -> {:error, :forbidden}
        {:error, _} -> token_scope(token)
      end
    end
  end

  def authenticate_runtime_token(raw) do
    with {:ok, token} <- fetch_raw_token(raw) do
      case Accounts.authenticate_runtime_token(token) do
        {:ok, scope} -> {:ok, scope}
        {:error, _} -> with {:ok, _scope} <- token_scope(token), do: {:error, :forbidden}
      end
    end
  end

  def refresh_scope(%Scope{token_id: nil} = scope), do: Accounts.refresh_scope(scope)

  def refresh_scope(%Scope{token_id: token_id} = scope) do
    with {:ok, token} <- fetch_token(token_id),
         do:
           to_owner(
             token,
             &Accounts.refresh_scope(scope, &1),
             &Runtime.refresh_runner_scope(scope, &1)
           )
  end

  def revoke_token(scope, id) do
    with {:ok, token} <- fetch_token(id) do
      case token.principal.kind do
        "workbench_provider" ->
          WorkbenchProviders.delete_workbench_provider_token(scope, token)

        "runner" ->
          Runtime.revoke_runner_token(scope, token)

        kind when kind in ["user", "runtime"] ->
          Accounts.delete_access_token(scope, token)
      end
    end
  end

  defp fetch_raw_token(raw) do
    case Tokens.fetch_by_raw(raw) do
      {:ok, token} -> {:ok, token}
      {:error, :not_found} -> {:error, :token_not_found}
    end
  end

  defp token_scope(token),
    do: to_owner(token, &Accounts.authenticate_token/1, &Runtime.authenticate_runner_token/1)

  defp fetch_token(id) do
    case Tokens.fetch(id) do
      {:ok, token} -> {:ok, token}
      {:error, :not_found} -> {:error, :token_not_found}
    end
  end

  defp to_owner(%AccessToken{principal: %Principal{kind: kind}} = token, accounts, _work)
       when kind in ["user", "runtime"], do: accounts.(token)

  defp to_owner(%AccessToken{principal: %Principal{kind: "runner"}} = token, _accounts, work),
    do: work.(token)

  defp to_owner(%AccessToken{}, _accounts, _work), do: {:error, :unknown_principal_kind}

  defp transact_change(fun) do
    result = Repo.transact(fun)
    if match?({:ok, _}, result), do: Floors.notify_change()
    result
  end
end
