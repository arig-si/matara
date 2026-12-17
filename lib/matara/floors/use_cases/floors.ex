defmodule Matara.Floors.UseCases.Floors do
  @moduledoc false
  import Ecto.Query
  import Matara.Repo, only: [fetch: 2]

  alias Matara.Access.Scope
  alias Matara.Floors
  alias Matara.Floors.Floor
  alias Matara.Floors.Queries
  alias Matara.Floors.UseCases
  alias Matara.Page
  alias Matara.Repo

  @topic "floors"

  def subscribe, do: Phoenix.PubSub.subscribe(Matara.PubSub, @topic)

  def notify_change, do: Phoenix.PubSub.broadcast(Matara.PubSub, @topic, :floors_changed)

  def fetch_floor(id), do: fetch(Queries.Floors.floors(), id)

  def floor_exists?(id), do: match?({:ok, _}, fetch_floor(id))

  def floor_deleted?(id), do: match?({:ok, _}, fetch(Queries.Floors.deleted_floors(), id))

  def lock_floor(id, mode), do: fetch(Queries.Floors.locked(Queries.Floors.floors(), mode), id)

  def floor_names(ids), do: ids |> Queries.Floors.names() |> Repo.all() |> Map.new()

  def list_floors(scope, page) do
    with :ok <- Bodyguard.permit(Floors, :list_floors, scope),
         do: paginate_floors(Queries.Floors.floors(), page)
  end

  def list_all_floors(%Scope{}, page), do: paginate_floors(Queries.Floors.floors(), page)

  defp paginate_floors(floors, page) do
    query =
      from floor in floors,
        select: %{
          id: floor.id,
          name: floor.name,
          top_group_name: floor.top_group_name,
          default_revision_id: floor.default_revision_id
        }

    Page.paginate(query, :id, page, & &1)
  end

  def list_floors_by_name(scope, limit) do
    with :ok <- Bodyguard.permit(Floors, :list_floors_by_name, scope) do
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

  def get_floor!(scope, id) do
    floors = Queries.Floors.floors()

    visible =
      if Bodyguard.permit?(Floors, :get_floor, scope), do: floors, else: where(floors, false)

    Repo.get_uuid!(visible, id)
  end

  def create_floor(scope, attrs) do
    with :ok <- Bodyguard.permit(Floors, :create_floor, scope) do
      transact_change(fn ->
        %Floor{} |> Floor.create_changeset(attrs) |> Repo.insert()
      end)
    end
  end

  def update_floor(scope, %Floor{} = floor, attrs) do
    with :ok <- Bodyguard.permit(Floors, :update_floor, scope, floor) do
      transact_change(fn -> floor |> Floor.update_changeset(attrs) |> Repo.update() end)
    end
  end

  def delete_floor(scope, %Floor{} = floor) do
    with :ok <- Bodyguard.permit(Floors, :delete_floor, scope, floor) do
      transact_change(fn ->
        floor |> Floor.delete_changeset(DateTime.utc_now()) |> Repo.update()
      end)
    end
  end

  @hard_delete_after_hours 12

  def floors_due_for_hard_delete(scope) do
    with :ok <- Bodyguard.permit(Floors, :hard_delete_floor, scope) do
      cutoff = DateTime.shift(DateTime.utc_now(), hour: -@hard_delete_after_hours)

      {:ok,
       Repo.all(
         from floor in Queries.Floors.deleted_floors(),
           where: floor.deleted_at <= ^cutoff,
           order_by: floor.deleted_at,
           select: floor.id
       )}
    end
  end

  def hard_delete_floor(scope, id) do
    with :ok <- Bodyguard.permit(Floors, :hard_delete_floor, scope),
         {:ok, floor} <- fetch(Queries.Floors.deleted_floors(), id),
         :ok <- UseCases.Files.delete_files(UseCases.Files.delete_floor_files(id)),
         {:ok, _floor} <- Repo.delete(floor) do
      {:ok, id}
    end
  end

  defp transact_change(fun) do
    outermost? = not Repo.in_transaction?()
    result = Repo.transact(fun)

    if outermost? and match?({:ok, _}, result), do: notify_change()
    result
  end
end
