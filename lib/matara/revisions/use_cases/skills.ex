defmodule Matara.Revisions.UseCases.Skills do
  @moduledoc "Skill archives named by a Revision: upload, listing, download and Station setup."

  import Ecto.Changeset
  import Ecto.Query
  import Matara.Access.Scope, only: [system: 0]
  import Matara.Files, only: [get_files: 2]

  alias Matara.{Files, Repo}
  alias Matara.Access.Scope
  alias Matara.Files.Storage
  alias Matara.Revisions.{Revision, Skill, Station, UseCases}
  alias Matara.Work.Page

  @key ~r/\A[a-z][a-z0-9-]{0,63}\z/
  @max_skill_entries 1_000
  @max_skill_bytes 33_554_432

  def put_skill(scope, revision_id, name, upload) do
    with {:ok, revision} <- UseCases.Revisions.mutable_revision(scope, revision_id),
         {:ok, %{name: name}} <- validate_name(name),
         {:ok, path} <- Files.upload_path(upload),
         :ok <- Files.validate_upload_size(path),
         :ok <- validate_archive(path),
         {:ok, skill} <- available_skill_name(revision, name) do
      Files.with_upload(system(), path, upload.content_type, fn batch ->
        UseCases.Revisions.mutate_revision(scope, revision_id, fn _revision ->
          register_skill(skill, batch)
        end)
      end)
    end
  end

  def delete_skill(scope, revision_id, name) do
    result =
      UseCases.Revisions.mutate_revision(scope, revision_id, fn revision ->
        with true <- is_binary(name) and Regex.match?(@key, name),
             %Skill{} = skill <- Repo.get_by(skills(revision.id), name: name),
             :ok <- skill_unused(revision.id, name),
             {:ok, file} <- Files.get_file(system(), skill.file_id),
             {:ok, deleted} <- Repo.delete(skill) do
          {:ok, {skill_metadata(deleted, file), file}}
        else
          {:error, _reason} = error -> error
          _missing -> {:error, :not_found}
        end
      end)

    with {:ok, {skill, file}} <- result do
      :ok = Files.delete_files(system(), [file])
      {:ok, skill}
    end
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
    with {:ok, station, revision} <- UseCases.Stations.runner_station(scope, station_id) do
      skills = Repo.all(assigned_skills(scope))
      {:ok, files} = get_files(system(), Enum.map(skills, & &1.file_id))

      archives =
        Map.new(skills, fn skill ->
          file = Map.fetch!(files, skill.file_id)
          {skill.name, %{name: skill.name, sha256: file.sha256, size: file.size}}
        end)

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
    with {:ok, query} <- skill_read_query(scope, revision_id),
         {:ok, page} <- Page.list(query, :name, page, & &1, @key),
         {:ok, files} <- get_files(system(), Enum.map(page.data, & &1.file_id)) do
      {:ok,
       %{page | data: Enum.map(page.data, &skill_metadata(&1, Map.fetch!(files, &1.file_id)))}}
    end
  end

  def get_skill(scope, revision_id, name) do
    with {:ok, query} <- skill_read_query(scope, revision_id),
         true <- is_binary(name) and Regex.match?(@key, name),
         %Skill{file_id: file_id} <- Repo.one(from skill in query, where: skill.name == ^name),
         {:ok, file} <- Files.get_file(system(), file_id) do
      {:ok, %{file | media_type: "application/gzip"}}
    else
      nil -> {:error, :not_found}
      false -> {:error, :not_found}
      {:error, _} = error -> error
    end
  end

  defp skill_read_query(scope, revision_id) do
    with {:ok, _revision} <- UseCases.Revisions.get_revision(scope, revision_id) do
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

  @doc "Copies the Skills to the fork, each with a new File of the same bytes."
  def copy_skills(source_revision_id, fork_revision_id) do
    skills = Repo.all(skills(source_revision_id))

    with {:ok, copies} <- Files.copy_files(system(), Enum.map(skills, & &1.file_id)) do
      rows =
        for skill <- skills do
          %{
            revision_id: fork_revision_id,
            name: skill.name,
            file_id: Map.fetch!(copies, skill.file_id)
          }
        end

      Repo.insert_all(Skill, rows)
      :ok
    end
  end

  def delete_floor_skills(scope, floor_id) do
    with :ok <- authorize(scope, :delete_floor_skills) do
      {_count, file_ids} =
        Repo.delete_all(from skill in floor_skills(floor_id), select: skill.file_id)

      {:ok, files} = get_files(system(), file_ids)
      Files.delete_files(system(), Map.values(files))
    end
  end

  def floor_skills?(floor_id), do: Repo.exists?(floor_skills(floor_id))

  defp floor_skills(floor_id) do
    revisions =
      from revision in Revision, where: revision.floor_id == ^floor_id, select: revision.id

    from skill in Skill, where: skill.revision_id in subquery(revisions)
  end

  defp skills(revision_id), do: from(skill in Skill, where: skill.revision_id == ^revision_id)

  defp register_skill(skill, batch) do
    with {:ok, skill} <- check_skill_name(skill),
         {:ok, [{_, file}]} <- Files.register_uploads(system(), batch),
         {:ok, saved} <- Repo.insert(put_change(skill, :file_id, file.id)) do
      {:ok, skill_metadata(saved, file)}
    end
  end

  defp available_skill_name(revision, name) do
    %Skill{revision_id: revision.id}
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

  defp skill_metadata(skill, file),
    do: skill |> Map.take([:id, :name]) |> Map.put(:file_sha256, file.sha256)

  defp authorize(%Scope{kind: :system}, :delete_floor_skills), do: :ok
  defp authorize(_scope, _action), do: {:error, :forbidden}
end
