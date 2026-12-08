defmodule Matara.Repositories do
  @moduledoc """
  The Git repositories of Work Orders and their Git storage.

  A Repository belongs to a Work Order by the Work Order's id, which it keeps as
  text, and keeps the id of the Work Order's Floor, which the storage needs to
  address it. Its name is unique in its Work Order, and it may be marked as a
  deliverable. Two creations of the same name leave one Repository: the unique
  index refuses the second row, and the storage of the refused one is removed.

  This context decides nothing about who may use a Repository; its caller has
  decided that. `Matara.CrossContext` asks `Matara.Work` first.

  `with_deliverable_bundles/2` bundles the deliverable Repositories of a Work
  Order that have commits and stages the bundles with `Matara.Files`, for the
  caller to record as Files.
  """

  import Ecto.Query

  alias Matara.{Files, Input, Page, Repo}
  alias Matara.Access.Scope
  alias Matara.Repositories.{GitStorage, Repository}

  @doc """
  Creates a Repository of the Work Order given as `work_order_id` and
  `floor_id`. `record` is called with the new Repository in the transaction
  that inserts it.
  """
  def create_repository(work_order, attrs, record) do
    with {:ok, changeset} <- Repository.prepare(work_order, attrs) do
      repository = Ecto.Changeset.apply_changes(changeset)

      case GitStorage.backend().create(repository, fn -> insert(changeset, record) end) do
        {:error, why} when is_binary(why) ->
          {:error, {:rule, "Could not create Repository #{repository.name}: #{why}"}}

        result ->
          result
      end
    end
  end

  defp insert(changeset, record) do
    Repo.transact(fn ->
      with {:ok, repository} <- Repo.insert(changeset) do
        record.(repository)
        {:ok, Repository.project(repository)}
      end
    end)
  end

  def list_repositories(work_order_id, page) do
    with {:ok, query} <- filter(in_work_order(work_order_id), page) do
      Page.paginate(query, :name, page, &Repository.project/1, Repository.name_format())
    end
  end

  def fetch_repository(work_order_id, name) do
    with true <- (is_binary(name) and Regex.match?(Repository.name_format(), name)) || :invalid,
         %Repository{} = repository <- Repo.get_by(in_work_order(work_order_id), name: name) do
      {:ok, repository}
    else
      :invalid -> {:error, :not_found}
      nil -> {:error, {:unknown_repository, work_order_id, name}}
    end
  end

  def serve(conn, repository, service, mode),
    do: GitStorage.backend().serve(conn, repository, service, mode)

  @doc """
  Bundles the deliverable Repositories of the Work Order and calls `record`
  with the staged batch of `Matara.Files.with_uploads/3`. Each upload carries
  the `name` of its Repository. A Repository without commits has no bundle.
  """
  def with_deliverable_bundles(work_order_id, record) do
    case deliverables(work_order_id) do
      [] -> Files.with_uploads(Scope.system(), [], record)
      repositories -> bundle(repositories, record)
    end
  end

  def deliverable_names(work_order_id),
    do: work_order_id |> deliverables() |> Enum.map(& &1.name)

  defp deliverables(work_order_id) do
    work_order_id
    |> in_work_order()
    |> where([r], r.deliverable)
    |> order_by([r], asc: r.name)
    |> Repo.all()
  end

  defp bundle([first | _] = repositories, record) do
    storage = GitStorage.backend()

    case GitStorage.with_staging_directory(fn dir ->
           with {:ok, bundles} <- prepare_bundles(storage, repositories, dir),
                do: Files.with_uploads(Scope.system(), bundles, record)
         end) do
      {:error, {:staging, reason}} ->
        bundle_error(first.name, reason |> :file.format_error() |> to_string())

      {:error, {:upload, %{name: name}, error}} ->
        bundle_error(name, error)

      result ->
        result
    end
  end

  defp prepare_bundles(storage, repositories, dir) do
    repositories
    |> Enum.reduce_while({:ok, []}, fn repository, {:ok, bundles} ->
      case prepare_bundle(storage, repository, dir) do
        {:ok, bundle} -> {:cont, {:ok, [bundle | bundles]}}
        :empty -> {:cont, {:ok, bundles}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, bundles} -> {:ok, Enum.reverse(bundles)}
      error -> error
    end
  end

  defp prepare_bundle(storage, repository, dir) do
    case storage.bundle(repository, dir) do
      {:ok, path} ->
        :ok = Files.validate_bundle_size!(path)
        {:ok, %{name: repository.name, path: path}}

      :empty ->
        :empty

      {:error, why} ->
        bundle_error(repository.name, why)
    end
  rescue
    error in File.Error -> bundle_error(repository.name, error)
  end

  defp bundle_error(name, %File.Error{} = error), do: bundle_error(name, Exception.message(error))

  defp bundle_error(name, why),
    do: {:error, {:rule, "Could not bundle the deliverable Repository #{name}: #{why}"}}

  defp in_work_order(id), do: from(r in Repository, where: r.work_order_id == ^id)

  defp filter(query, %{"deliverable" => value}) when value in [true, false, "true", "false"] do
    deliverable = value in [true, "true"]
    {:ok, where(query, [r], r.deliverable == ^deliverable)}
  end

  defp filter(_query, %{"deliverable" => _}),
    do: Input.invalid_input(:deliverable, "must be a boolean")

  defp filter(query, _page), do: {:ok, query}
end
