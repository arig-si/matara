defmodule Matara.Revisions.UseCases.Revisions do
  import Ecto.Query
  import Matara.Repo, only: [fetch: 2]
  import Matara.Revisions.Queries.Revisions, only: [fetch_visible_floor: 2, visible_revisions: 1]

  alias Matara.{Floors, Repo}
  alias Matara.Access.Scope
  alias Matara.Revisions.{Revision, StationGroup}
  alias Matara.Work.Page

  def get_revision(scope, id) do
    with :ok <- authorize(scope, :get_revision),
         {:ok, revision} <- fetch(visible_revisions(scope), id) do
      {:ok, revision_projection(revision)}
    end
  end

  def list_revisions(scope, floor_id, page) do
    with :ok <- authorize(scope, :list_revisions),
         {:ok, _floor} <- fetch_visible_floor(scope, floor_id) do
      query = from rev in visible_revisions(scope), where: rev.floor_id == ^floor_id
      Page.list(query, :id, page, &revision_projection/1)
    end
  end

  def create_first_revision(scope, floor) do
    with :ok <- authorize(scope, :create_first_revision) do
      Repo.transact(fn ->
        with {:ok, revision} <- Repo.insert(%Revision{floor_id: floor.id, number: 1}),
             {:ok, _group} <-
               Repo.insert(%StationGroup{revision_id: revision.id, name: floor.top_group_name}) do
          {:ok, revision_projection(revision)}
        end
      end)
    end
  end

  def update_revision(scope, id, attrs) do
    mutate_revision(scope, id, fn revision ->
      with {:ok, revision} <- revision |> Revision.changeset(attrs) |> Repo.update() do
        {:ok, revision_projection(revision)}
      end
    end)
  end

  def mutate_revision(scope, id, fun) do
    with_locked_revision(scope, id, fn revision ->
      with {:ok, revision} <- require_mutable(revision), do: fun.(revision)
    end)
  end

  def with_locked_revision(scope, id, fun) do
    transact_change(fn ->
      with {:ok, revision} <- revision_for_admin(scope, :with_locked_revision, id),
           {:ok, _floor} <- Floors.lock_floor(revision.floor_id, :update),
           {:ok, revision} <- fetch(lock(Revision, "FOR UPDATE"), id) do
        fun.(revision)
      end
    end)
  end

  def mutable_revision(scope, id) do
    with {:ok, revision} <- revision_for_admin(scope, :mutable_revision, id),
         do: require_mutable(revision)
  end

  defp require_mutable(%Revision{frozen: true}), do: {:error, :conflict}
  defp require_mutable(%Revision{} = revision), do: {:ok, revision}

  defp revision_for_admin(scope, action, id) do
    with {:ok, revision} <- fetch(visible_revisions(scope), id),
         :ok <- authorize(scope, action),
         do: {:ok, revision}
  end

  @reads [:get_revision, :list_revisions]

  @admin_actions [:create_first_revision, :mutable_revision, :with_locked_revision]

  defp authorize(%Scope{kind: :system}, _action), do: :ok
  defp authorize(%Scope{kind: :person}, action) when action in @reads, do: :ok
  defp authorize(%Scope{kind: :runner}, action) when action in @reads, do: :ok

  defp authorize(%Scope{kind: :person} = scope, action) when action in @admin_actions,
    do: require_admin(scope)

  defp authorize(_scope, _action), do: {:error, :forbidden}

  defp require_admin(scope) do
    if Scope.admin?(scope), do: :ok, else: {:error, :forbidden}
  end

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
