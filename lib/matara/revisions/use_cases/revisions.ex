defmodule Matara.Revisions.UseCases.Revisions do
  import Ecto.Query
  import Matara.Repo, only: [fetch: 2]

  import Matara.Revisions.Queries.Revisions,
    only: [floor_visible?: 2, visible_revisions: 1]

  alias Matara.{Floors, Repo, Revisions}
  alias Matara.Revisions.{Revision, StationGroup}
  alias Matara.Page

  def get_revision!(scope, id) do
    revisions = visible_revisions(scope)

    visible =
      if Bodyguard.permit?(Revisions, :get_revision, scope),
        do: revisions,
        else: where(revisions, false)

    Repo.get_uuid!(visible, id)
  end

  def list_revisions(scope, floor_id, page) do
    with :ok <- Bodyguard.permit(Revisions, :list_revisions, scope),
         true <- floor_visible?(scope, floor_id) || {:error, :not_found} do
      query = from rev in visible_revisions(scope), where: rev.floor_id == ^floor_id
      Page.paginate(query, :id, page, &revision_projection/1)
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
    with :ok <- Bodyguard.permit(Revisions, :update_revision, scope, revision),
         {:ok, revision} <- require_mutable(revision) do
      transact_change(fn -> update_mutable(Revision.changeset(revision, attrs)) end)
    end
  end

  # Filtering on `frozen` refuses a Revision that an order froze after it was read.
  defp update_mutable(changeset) do
    changeset
    |> Ecto.Changeset.optimistic_lock(:frozen, & &1)
    |> Repo.update(stale_error_field: :frozen)
    |> case do
      {:error, %{errors: [frozen: {_message, [stale: true]}]}} -> {:error, :conflict}
      result -> result
    end
  end

  def mutate_revision(id, fun) do
    with_locked_revision(id, fn revision ->
      with {:ok, revision} <- require_mutable(revision), do: fun.(revision)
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

  def mutable_revision(id) do
    with {:ok, revision} <- fetch(Revision, id), do: require_mutable(revision)
  end

  defp require_mutable(%Revision{frozen: true}), do: {:error, :conflict}
  defp require_mutable(%Revision{} = revision), do: {:ok, revision}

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
