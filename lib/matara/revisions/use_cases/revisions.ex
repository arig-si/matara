defmodule Matara.Revisions.UseCases.Revisions do
  @moduledoc false
  import Ecto.Query
  import Matara.Repo, only: [fetch: 2]

  alias Matara.Access.Scope
  alias Matara.Floors
  alias Matara.Ids
  alias Matara.Input
  alias Matara.Page
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Revisions.Queries
  alias Matara.Revisions.Revision
  alias Matara.Revisions.StationGroup

  @frozen "is frozen"

  def fetch_floor_revision_by_number(floor_id, number) do
    case Repo.one(Queries.Revisions.floor_revision_by_number(floor_id, number)) do
      nil -> {:error, :not_found}
      revision -> {:ok, revision}
    end
  end

  def floor_revision_tabs(floor_id, selected_number, limit) do
    query = Queries.Revisions.floor_revision_tabs(floor_id)

    {newest, rest} =
      query
      |> order_by([rev], desc: rev.number)
      |> limit(^(limit + 1))
      |> Repo.all()
      |> Enum.split(limit)

    selected = Enum.find(newest, &(&1.number == selected_number))

    older =
      if selected || is_nil(selected_number),
        do: [],
        else: Repo.all(from rev in query, where: rev.number == ^selected_number)

    %{data: newest ++ older, more?: rest != []}
  end

  def revision_numbers(revision_ids),
    do: revision_ids |> Queries.Revisions.revision_numbers() |> Repo.all() |> Map.new()

  def revision_counts(floor_ids),
    do: floor_ids |> Queries.Revisions.revision_counts() |> Repo.all() |> Map.new()

  def revision_topology(revision_id) do
    floor = Repo.one!(Queries.Revisions.topology_floor(revision_id))
    groups = Repo.all(Queries.Revisions.topology_groups(revision_id))
    stations = Repo.all(Queries.Revisions.topology_stations(revision_id))

    %{
      floor: floor,
      groups: Enum.group_by(groups, & &1.parent_group_id),
      stations: Enum.group_by(stations, & &1.group_id),
      names: Map.new(stations, &{&1.id, &1.name})
    }
  end

  def all_groups_rooted?(revision_id),
    do: not Repo.exists?(Queries.Revisions.unrooted_groups(revision_id))

  def get_revision!(scope, id) do
    Bodyguard.permit!(Revisions, :get_revision, scope)
    Revision |> Repo.get!(id) |> Repo.preload([:stations, :groups, :skills])
  end

  def fetch_revision(%Scope{}, id), do: Repo.fetch(Revision, id)

  def handoff_rounds(%Scope{}, revision_id),
    do: Repo.one!(from rev in Revision, where: rev.id == ^revision_id, select: rev.handoff_rounds)

  def list_revisions(scope, floor_id, page) do
    with :ok <- Bodyguard.permit(Revisions, :list_revisions, scope),
         true <- Floors.floor_exists?(floor_id) || {:error, :not_found} do
      query = Queries.Revisions.floor_revisions(floor_id)

      with {:ok, page} <-
             Page.paginate(query, :id, page, &revision_projection/1, Ids.revision_id_format()) do
        {:ok, %{page | next_after: page.next_after && to_string(page.next_after)}}
      end
    end
  end

  def create_first_revision(scope, floor) do
    with :ok <- Bodyguard.permit(Revisions, :create_first_revision, scope) do
      Repo.transact(fn ->
        with {:ok, revision} <- Repo.insert(%Revision{floor_id: floor.id, number: 1}),
             {:ok, _group} <-
               Repo.insert(%StationGroup{revision_id: revision.id, name: floor.top_group_name}) do
          {:ok, revision_projection(revision)}
        end
      end)
    end
  end

  def update_revision(scope, %Revision{} = revision, attrs) do
    with :ok <- Bodyguard.permit(Revisions, :update_revision, scope, revision) do
      transact_change(fn -> update_mutable(Revision.changeset(revision, attrs)) end)
    end
  end

  # Filtering on `frozen` refuses a Revision that an order froze after it was read.
  defp update_mutable(%{data: %{frozen: true}} = changeset),
    do: Input.refuse(changeset, :revision, @frozen)

  defp update_mutable(changeset) do
    changeset
    |> Ecto.Changeset.optimistic_lock(:frozen, & &1)
    |> Repo.update(stale_error_field: :revision, stale_error_message: @frozen)
  end

  def mutate_revision(%{revision_id: id} = record, fun) do
    with_locked_revision(id, fn
      %Revision{frozen: true} -> refuse_frozen(record)
      revision -> fun.(revision)
    end)
  end

  def with_locked_revision(id, fun) do
    transact_change(fn ->
      with {:ok, revision} <- fetch(Revision, id),
           {:ok, _floor} <- Floors.lock_floor(revision.floor_id, :update),
           {:ok, revision} <- fetch(lock(Revision, "FOR UPDATE"), id) do
        fun.(revision)
      end
    end)
  end

  def mutable_revision(%{revision_id: id} = record) do
    case fetch(Revision, id) do
      {:ok, %Revision{frozen: true}} -> refuse_frozen(record)
      {:ok, revision} -> {:ok, revision}
      {:error, :not_found} -> Input.refuse(record, :revision_id, "does not exist")
    end
  end

  defp refuse_frozen(record), do: Input.refuse(record, :revision, @frozen)

  defp transact_change(fun) do
    outermost? = not Repo.in_transaction?()
    result = Repo.transact(fun)

    if outermost? and match?({:ok, _}, result), do: Floors.notify_change()
    result
  end

  defp revision_projection(revision),
    do:
      Map.take(revision, [
        :id,
        :floor_id,
        :number,
        :frozen,
        :runtime,
        :handoff_rounds,
        :load_on_start
      ])
end
