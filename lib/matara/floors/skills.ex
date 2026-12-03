defmodule Matara.Floors.Skills do
  @moduledoc "Skill archives named by a Revision: upload, listing, download and Station setup."

  import Ecto.Changeset
  import Ecto.Query

  alias Matara.{Accounts, Files, Floors, Repo}
  alias Matara.Accounts.Scope
  alias Matara.Files.Storage
  alias Matara.Floors.{Skill, Station}
  alias Matara.Work.Page

  @key ~r/\A[a-z][a-z0-9-]{0,63}\z/
  @max_skill_entries 1_000
  @max_skill_bytes 33_554_432

  def put_skill(scope, revision_id, name, upload) do
    with {:ok, revision} <- Floors.mutable_revision(scope, revision_id),
         {:ok, %{name: name}} <- validate_name(name),
         {:ok, path} <- Files.upload_path(upload),
         :ok <- Files.validate_upload_size(path),
         :ok <- validate_archive(path),
         {:ok, skill} <- available_skill_name(revision, name) do
      Files.with_upload(Scope.system(), revision.floor_id, path, upload.content_type, fn batch ->
        Floors.mutate_revision(scope, revision_id, fn revision ->
          register_skill(revision.floor_id, skill, batch)
        end)
      end)
    end
  end

  def delete_skill(scope, revision_id, name) do
    Floors.mutate_revision(scope, revision_id, fn revision ->
      with true <- is_binary(name) and Regex.match?(@key, name),
           %Skill{} = skill <- Repo.get_by(skills(revision.id), name: name),
           :ok <- skill_unused(revision.id, name),
           {:ok, deleted} <- Repo.delete(skill) do
        {:ok, skill_metadata(deleted)}
      else
        {:error, _reason} = error -> error
        _missing -> {:error, :not_found}
      end
    end)
  end

  defp skill_unused(revision_id, name) do
    if Repo.exists?(
         from station in Station,
           where: station.revision_id == ^revision_id and ^name in station.skills
       ),
       do: {:error, :conflict},
       else: :ok
  end

  def station_setup(scope, station_id) do
    with {:ok, station, revision} <- Floors.runner_station(scope, station_id),
         {:ok, files} <- Files.files_query(Scope.system()) do
      archives =
        from(skill in assigned_skills(scope),
          join: file in ^files,
          on: file.floor_id == skill.floor_id and file.sha256 == skill.file_sha256,
          select: {skill.name, %{name: skill.name, sha256: file.sha256, size: file.size}}
        )
        |> Repo.all()
        |> Map.new()

      if Enum.all?(station.skills, &Map.has_key?(archives, &1)) do
        {:ok,
         %{
           station_id: station.id,
           floor_revision_id: revision.id,
           load_on_start: revision.load_on_start,
           skills: Enum.map(station.skills, &Map.fetch!(archives, &1))
         }}
      else
        {:error, :not_found}
      end
    end
  end

  def list_skills(scope, revision_id, page) do
    with {:ok, query} <- skill_read_query(scope, revision_id) do
      Page.list(query, :name, page, &skill_metadata/1, @key)
    end
  end

  def get_skill(scope, revision_id, name) do
    with {:ok, query} <- skill_read_query(scope, revision_id),
         {:ok, files} <- Files.files_query(Scope.system()),
         true <- is_binary(name) and Regex.match?(@key, name) do
      query =
        from skill in query,
          where: skill.name == ^name,
          join: file in ^files,
          on: file.floor_id == skill.floor_id and file.sha256 == skill.file_sha256,
          select: file

      case Repo.one(query) do
        nil -> {:error, :not_found}
        file -> {:ok, %{Files.download(file) | media_type: "application/gzip"}}
      end
    else
      false -> {:error, :not_found}
      {:error, _} = error -> error
    end
  end

  defp skill_read_query(scope, revision_id) do
    with {:ok, _revision} <- Floors.get_revision(scope, revision_id),
         {:ok, scope} <- Accounts.refresh_scope(scope) do
      case scope do
        %Scope{kind: :runner} ->
          {:ok, from(skill in assigned_skills(scope), where: skill.revision_id == ^revision_id)}

        %Scope{kind: :person} ->
          if Scope.admin?(scope), do: {:ok, skills(revision_id)}, else: {:error, :not_found}
      end
    end
  end

  @doc "Query of the Skills assigned to the runner's Station."
  def assigned_skills(%Scope{station_id: station_id}) do
    from skill in Skill,
      join: station in Station,
      on: station.revision_id == skill.revision_id and station.id == ^station_id,
      where: skill.name in station.skills
  end

  def validate_skill_names(_revision_id, []), do: :ok

  def validate_skill_names(revision_id, names) do
    existing =
      from(skill in skills(revision_id), where: skill.name in ^names, select: skill.name)
      |> Repo.all()
      |> MapSet.new()

    case Enum.find(names, &(not MapSet.member?(existing, &1))) do
      nil -> :ok
      missing -> {:error, missing}
    end
  end

  def copy_skills(source_revision_id, fork_revision_id) do
    query =
      from skill in skills(source_revision_id),
        select: %{
          revision_id: type(^fork_revision_id, :binary_id),
          floor_id: skill.floor_id,
          name: skill.name,
          file_sha256: skill.file_sha256
        }

    Repo.insert_all(Skill, query)
    :ok
  end

  defp skills(revision_id), do: from(skill in Skill, where: skill.revision_id == ^revision_id)

  defp register_skill(floor_id, skill, batch) do
    with {:ok, skill} <- check_skill_name(skill),
         {:ok, [{_, file}]} <- Files.register_uploads(Scope.system(), floor_id, batch),
         {:ok, saved} <- Repo.insert(put_change(skill, :file_sha256, file.sha256)) do
      {:ok, skill_metadata(saved)}
    end
  end

  defp available_skill_name(revision, name) do
    %Skill{revision_id: revision.id, floor_id: revision.floor_id}
    |> change(name: name)
    |> unique_constraint(:name, name: :skills_revision_id_name_index)
    |> check_skill_name()
  end

  defp check_skill_name(changeset) do
    changeset = unsafe_validate_unique(changeset, [:revision_id, :name], Repo, error_key: :name)

    if changeset.valid?, do: {:ok, changeset}, else: {:error, changeset}
  end

  defp validate_name(name) do
    {%{}, %{name: :string}}
    |> cast(%{name: name}, [:name], empty_values: [])
    |> validate_required(:name)
    |> validate_format(:name, @key)
    |> apply_action(:validate)
  end

  defp validate_archive(path) do
    with {:ok, entries} <- :erl_tar.table(String.to_charlist(path), [:compressed, :verbose]),
         true <- length(entries) <= @max_skill_entries,
         true <- Enum.sum_by(entries, &elem(&1, 2)) <= @max_skill_bytes,
         true <- Enum.any?(entries, &skill_entry?/1) do
      :ok
    else
      _ -> Storage.upload_error("must be a valid Skill archive")
    end
  rescue
    # Malformed archive metadata can raise inside :erl_tar.
    _error in [ArgumentError, ArithmeticError, CaseClauseError, FunctionClauseError, MatchError] ->
      Storage.upload_error("must be a valid Skill archive")
  end

  defp skill_entry?({name, :regular, _, _, _, _, _}), do: skill_path?(name)
  defp skill_entry?(_entry), do: false

  defp skill_path?(~c"./" ++ name), do: skill_path?(name)
  defp skill_path?(name), do: name == ~c"SKILL.md"

  defp skill_metadata(skill), do: Map.take(skill, [:id, :name, :file_sha256])
end
