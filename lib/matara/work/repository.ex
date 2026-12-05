defmodule Matara.Work.Repository do
  @moduledoc false
  use Matara.Schema
  import Ecto.Changeset
  import Ecto.Query

  alias Matara.{Files, Repo}
  alias Matara.Access.Scope
  alias Matara.Input
  alias Matara.Page
  alias Matara.Work.GitStorage

  @name ~r/\A[A-Za-z0-9][A-Za-z0-9_-]{0,62}\z/

  @type t :: %__MODULE__{}

  schema "work_repositories" do
    field :order_id, :binary_id
    field :floor_id, :binary_id, virtual: true
    field :name, :string
    field :deliverable, :boolean, default: false
  end

  def prepare(order_id, attrs) do
    with deliverable when is_boolean(deliverable) <- Map.get(attrs, "deliverable", false) do
      %__MODULE__{
        id: Ecto.UUID.generate(version: 7),
        order_id: order_id,
        deliverable: deliverable
      }
      |> cast(attrs, [:name], empty_values: [])
      |> validate_required(:name)
      |> validate_format(:name, @name)
      |> unique_constraint(:name, name: :work_repositories_order_id_name_index)
      |> then(fn changeset ->
        if changeset.valid?, do: {:ok, changeset}, else: {:error, changeset}
      end)
    else
      _ -> Input.invalid_input(:deliverable, "must be a boolean")
    end
  end

  def fetch(order_id, name) do
    if is_binary(name) and Regex.match?(@name, name) do
      case Repo.get_by(in_order(order_id), name: name) do
        nil -> {:error, {:unknown_repository, order_id, name}}
        repository -> {:ok, repository}
      end
    else
      {:error, :not_found}
    end
  end

  def deliverables(order_id) do
    order_id
    |> in_order()
    |> where([r], r.deliverable)
    |> order_by([r], asc: r.name)
    |> Repo.all()
  end

  def with_bundles([], _floor_id, return),
    do: Files.with_uploads(Scope.system(), [], &return.(&1, []))

  def with_bundles([first | _] = repositories, floor_id, return) do
    storage = GitStorage.backend()

    case GitStorage.with_staging_directory(fn dir ->
           with {:ok, bundles, empty} <-
                  Enum.reduce_while(repositories, {:ok, [], []}, fn repository, acc ->
                    prepare_bundle(storage, %{repository | floor_id: floor_id}, acc, dir)
                  end) do
             Files.with_uploads(Scope.system(), Enum.reverse(bundles), fn batch ->
               return.(batch, Enum.reverse(empty))
             end)
           end
         end) do
      {:error, {:staging, reason}} ->
        bundle_error(first.name, reason |> :file.format_error() |> to_string())

      {:error, {:upload, %{name: name}, error}} ->
        bundle_error(name, error)

      result ->
        result
    end
  end

  defp prepare_bundle(storage, repository, {:ok, bundles, empty}, dir) do
    case storage.bundle(repository, dir) do
      {:ok, path} ->
        :ok = Files.validate_bundle_size!(path)
        {:cont, {:ok, [%{name: repository.name, path: path} | bundles], empty}}

      :empty ->
        {:cont, {:ok, bundles, [repository.name | empty]}}

      {:error, why} ->
        {:halt, bundle_error(repository.name, why)}
    end
  rescue
    error in File.Error -> {:halt, bundle_error(repository.name, error)}
  end

  defp bundle_error(name, %File.Error{} = error), do: bundle_error(name, Exception.message(error))

  defp bundle_error(name, why),
    do: {:error, {:rule, "Could not bundle the deliverable Repository #{name}: #{why}"}}

  def list(order_id, page) do
    with {:ok, query} <- filter(in_order(order_id), page) do
      Page.paginate(query, :name, page, &project/1, @name)
    end
  end

  defp in_order(id), do: from(r in __MODULE__, where: r.order_id == ^id)

  defp filter(query, %{"deliverable" => value}) when value in [true, false, "true", "false"] do
    deliverable = value in [true, "true"]
    {:ok, where(query, [r], r.deliverable == ^deliverable)}
  end

  defp filter(_query, %{"deliverable" => _}),
    do: Input.invalid_input(:deliverable, "must be a boolean")

  defp filter(query, _page), do: {:ok, query}

  def project(repository), do: Map.take(repository, [:id, :order_id, :name, :deliverable])
end
