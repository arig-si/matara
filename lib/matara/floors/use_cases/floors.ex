defmodule Matara.Floors.UseCases.Floors do
  import Ecto.Query
  import Ecto.Changeset
  import Matara.Access.Scope, only: [is_admin: 1]
  import Matara.Repo, only: [fetch: 2, update: 1]

  alias Matara.Repo
  alias Matara.Access.Scope
  alias Matara.Floors.{Floor, Queries, UseCases}
  alias Matara.Page

  def notify_change,
    do: Phoenix.PubSub.broadcast(Matara.PubSub, Queries.Floors.floors_topic(), :floors_changed)

  def list_floors(scope, page, runner_floor_ids) do
    with :ok <- authorize(scope, :list_floors),
         {:ok, listed} <- listed_floors(scope, runner_floor_ids) do
      query =
        from floor in listed,
          select: %{
            id: floor.id,
            name: floor.name,
            top_group_name: floor.top_group_name,
            default_revision_id: floor.default_revision_id
          }

      Page.paginate(query, :id, page, & &1)
    end
  end

  def list_floors_by_name(scope, limit) do
    with :ok <- authorize(scope, :list_floors_by_name) do
      rows =
        Repo.all(
          from floor in Queries.Floors.floors(),
            order_by: [asc: floor.name, asc: floor.id],
            limit: ^(limit + 1),
            select: %{
              id: floor.id,
              name: floor.name,
              default_revision_id: floor.default_revision_id
            }
        )

      {data, rest} = Enum.split(rows, limit)
      {:ok, %{data: data, more?: rest != []}}
    end
  end

  def get_floor(scope, id) do
    with :ok <- authorize(scope, :get_floor),
         {:ok, floor} <- fetch(Queries.Floors.floors(), id) do
      {:ok, Map.take(floor, [:id, :name, :default_revision_id])}
    end
  end

  def create_floor(scope, attrs) do
    transact_change(fn ->
      with :ok <- authorize(scope, :create_floor) do
        %Floor{} |> Floor.create_changeset(attrs) |> Repo.insert()
      end
    end)
  end

  def set_default_revision(scope, floor, revision_id) do
    with :ok <- authorize(scope, :set_default_revision) do
      floor |> change(default_revision_id: revision_id) |> update()
    end
  end

  def rename_floor(scope, id, attrs) do
    with_locked_floor(scope, :rename_floor, id, fn floor ->
      floor |> Floor.update_changeset(attrs) |> update()
    end)
  end

  def mark_floor_deleted(scope, id) do
    with_locked_floor(scope, :delete_floor, id, fn floor ->
      floor |> change(deleted_at: DateTime.utc_now()) |> update()
    end)
  end

  @hard_delete_after_hours 12

  def floors_due_for_hard_delete(scope) do
    with :ok <- authorize(scope, :hard_delete_floor) do
      cutoff = DateTime.add(DateTime.utc_now(), -@hard_delete_after_hours, :hour)

      {:ok,
       Repo.all(
         from floor in Queries.Floors.deleted_floors(),
           where: floor.deleted_at <= ^cutoff,
           order_by: floor.deleted_at,
           select: floor.id
       )}
    end
  end

  def fetch_deleted_floor(scope, id) do
    with :ok <- authorize(scope, :hard_delete_floor),
         do: fetch(Queries.Floors.deleted_floors(), id)
  end

  def hard_delete_floor(scope, id) do
    with {:ok, floor} <- fetch_deleted_floor(scope, id),
         :ok <- UseCases.Files.delete_files(UseCases.Files.delete_floor_files(id)),
         {:ok, _floor} <- Repo.delete(floor) do
      {:ok, id}
    end
  end

  defp with_locked_floor(scope, action, id, fun) do
    transact_change(fn ->
      with {:ok, _floor} <- Queries.Floors.fetch_floor(id),
           :ok <- authorize(scope, action),
           {:ok, floor} <- Queries.Floors.lock_floor(id, :update) do
        fun.(floor)
      end
    end)
  end

  defp listed_floors(%Scope{kind: :runner}, %Ecto.Query{} = floor_ids),
    do: {:ok, from(floor in Queries.Floors.floors(), where: floor.id in subquery(floor_ids))}

  defp listed_floors(%Scope{kind: :runner}, _floor_ids), do: {:error, :forbidden}

  defp listed_floors(%Scope{kind: kind}, _floor_ids) when kind in [:person, :runtime, :system],
    do: {:ok, Queries.Floors.floors()}

  defp transact_change(fun) do
    outermost? = not Repo.in_transaction?()
    result = Repo.transact(fun)

    if outermost? and match?({:ok, _}, result), do: notify_change()
    result
  end

  @admin_actions [:create_floor, :set_default_revision, :rename_floor, :delete_floor]

  defp authorize(%Scope{kind: :system}, _action), do: :ok
  defp authorize(%Scope{kind: :runtime}, :list_floors), do: :ok
  defp authorize(%Scope{kind: :person}, :list_floors), do: :ok
  defp authorize(%Scope{kind: :runner}, :list_floors), do: :ok

  defp authorize(%Scope{kind: :person}, action) when action in [:list_floors_by_name, :get_floor],
    do: :ok

  defp authorize(scope, action) when is_admin(scope) and action in @admin_actions, do: :ok
  defp authorize(_scope, _action), do: {:error, :forbidden}
end
