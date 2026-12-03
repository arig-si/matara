defmodule Matara.Files do
  @moduledoc "Floor-local Files and the Skill archives named by a Revision."

  import Ecto.Changeset
  import Ecto.Query

  alias Matara.{Accounts, Floors, Repo}
  alias Matara.Accounts.Scope
  alias Matara.Files.{File, Skill, Storage}
  alias Matara.Floors.{Floor, Revision, Station}
  alias Matara.History.Event
  alias Matara.Work.{Access, Order, Page}

  @digest ~r/\A[a-f0-9]{64}\z/
  @key ~r/\A[a-z][a-z0-9-]{0,63}\z/
  @max_skill_entries 1_000
  @max_skill_bytes 33_554_432

  def put_file(scope, floor_id, upload) do
    with :ok <- Floors.authorize_file(scope, floor_id, :write),
         {:ok, path} <- upload_path(upload) do
      with_upload(floor_id, path, upload.content_type, fn batch ->
        lock_floor(floor_id, fn ->
          with :ok <- Floors.authorize_file(scope, floor_id, :write),
               {:ok, [{_, file}]} <- register_uploads(floor_id, batch) do
            {:ok, file_metadata(file)}
          end
        end)
      end)
    end
  end

  def validate_bundle_size!(path) do
    case Storage.check_size(path) do
      :ok ->
        :ok

      {:error, reason} ->
        raise Elixir.File.Error, action: "prepare File", path: path, reason: reason
    end
  end

  def list_files(scope, floor_id, page) do
    with {:ok, query} <- file_read_query(scope, floor_id) do
      Page.list(query, :sha256, page, &file_metadata/1, @digest)
    end
  end

  def get_file(scope, floor_id, sha256) do
    with {:ok, query} <- file_read_query(scope, floor_id),
         true <- digest?(sha256),
         %File{} = file <- Repo.one(from file in query, where: file.sha256 == ^sha256) do
      {:ok, download(file)}
    else
      {:error, _} = error -> error
      _ -> {:error, :not_found}
    end
  end

  defp file_read_query(scope, floor_id) do
    with :ok <- Floors.authorize_file(scope, floor_id, :read),
         {:ok, scope} <- Accounts.refresh_scope(scope) do
      query = from file in File, as: :file, where: file.floor_id == ^floor_id
      {:ok, visible_files(query, scope)}
    end
  end

  defp visible_files(query, %Scope{kind: :person, role: role}) when role in [:owner, :admin],
    do: query

  defp visible_files(query, %Scope{kind: :runner} = scope) do
    archives =
      from skill in assigned_skills(scope),
        where:
          skill.floor_id == parent_as(:file).floor_id and
            skill.file_sha256 == parent_as(:file).sha256,
        select: 1

    where(query, exists(subquery(attachments(scope))) or exists(subquery(archives)))
  end

  defp visible_files(query, %Scope{kind: :person} = scope) do
    where(query, exists(subquery(attachments(scope))))
  end

  defp attachments(scope) do
    # Read the attempt's attachments from History after the current return is cleared.
    returned =
      from event in Event,
        where:
          event.order_id == parent_as(:item).order_id and event.item_id == parent_as(:item).id and
            event.kind == "returned",
        where:
          fragment(
            "? -> 'attachments' @> jsonb_build_array(jsonb_build_object('file', jsonb_build_object('sha256', ?)))",
            event.detail,
            parent_as(:file).sha256
          ),
        select: 1

    from item in Access.items(scope),
      as: :item,
      join: order in Order,
      on: item.order_id == order.id,
      join: revision in Revision,
      on: order.revision_id == revision.id,
      where: revision.floor_id == parent_as(:file).floor_id,
      where:
        fragment(
          "to_jsonb(? || ?) @> jsonb_build_array(jsonb_build_object('file_sha256', ?))",
          item.attachments,
          item.returned_attachments,
          parent_as(:file).sha256
        ) or exists(subquery(returned)),
      select: 1
  end

  def digest?(sha256), do: is_binary(sha256) and Regex.match?(@digest, sha256)

  def file_attachable?(%Scope{kind: :runner} = scope, floor_id, sha256) do
    with true <- digest?(sha256),
         {:ok, query} <- file_read_query(scope, floor_id) do
      Repo.exists?(from file in query, where: file.sha256 == ^sha256)
    else
      _ -> false
    end
  end

  def file_attachable?(_scope, floor_id, sha256) do
    digest?(sha256) and
      Repo.exists?(
        from file in File,
          where: file.floor_id == ^floor_id and file.sha256 == ^sha256
      )
  end

  @doc "The digests of a Floor's Files, as `remove_floor_files/2` takes them."
  def floor_files(floor_id) do
    Repo.all(
      from file in File,
        where: file.floor_id == ^floor_id,
        order_by: file.id,
        select: file.sha256
    )
  end

  @doc """
  Removes from storage the Files a deleted Floor had. Run it after the Floor's
  rows are gone: a File another Floor still has is kept. Safe to repeat.
  """
  def remove_floor_files(floor_id, digests \\ []) do
    {backend, config} = Storage.backend()
    backend.delete(floor_id, digests, config)
  end

  def stream_file(%{storage_key: key}, acc, receive_chunk) do
    {backend, config} = Storage.backend()
    backend.get(key, acc, receive_chunk, config)
  end

  def put_skill(scope, revision_id, name, upload) do
    with {:ok, revision} <- Floors.mutable_revision(scope, revision_id),
         {:ok, %{name: name}} <- validate_name(name),
         {:ok, path} <- upload_path(upload),
         :ok <- validate_upload_size(path),
         :ok <- validate_archive(path),
         {:ok, skill} <- available_skill_name(revision, name) do
      with_upload(revision.floor_id, path, upload.content_type, fn batch ->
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
    with {:ok, station, revision} <- Floors.runner_station(scope, station_id) do
      archives =
        from(skill in assigned_skills(scope),
          join: file in File,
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
         true <- is_binary(name) and Regex.match?(@key, name) do
      query =
        from skill in query,
          where: skill.name == ^name,
          join: file in File,
          on: file.floor_id == skill.floor_id and file.sha256 == skill.file_sha256,
          select: file

      case Repo.one(query) do
        nil -> {:error, :not_found}
        file -> {:ok, %{download(file) | media_type: "application/gzip"}}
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

  defp assigned_skills(%Scope{station_id: station_id}) do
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
         {:ok, [{_, file}]} <- register_uploads(floor_id, batch),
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

  defp register_file(floor_id, metadata, content_type) do
    attrs =
      Map.merge(metadata, %{floor_id: floor_id, media_type: Storage.media_type(content_type)})

    Repo.insert_all(File, [attrs],
      on_conflict: :nothing,
      conflict_target: [:floor_id, :sha256]
    )

    Repo.get_by!(File, floor_id: floor_id, sha256: metadata.sha256)
  end

  # Serialize generic File publication with Floor deletion.
  defp lock_floor(floor_id, fun) do
    Repo.transact(fn ->
      case Repo.one(
             from floor in Floor,
               where: floor.id == ^floor_id,
               select: floor.id,
               lock: "FOR KEY SHARE"
           ) do
        nil -> {:error, :not_found}
        _floor -> fun.()
      end
    end)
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

  defp file_metadata(file), do: Map.take(file, [:id, :sha256, :media_type, :size])
  defp skill_metadata(skill), do: Map.take(skill, [:id, :name, :file_sha256])

  defp download(file) do
    Map.put(file_metadata(file), :storage_key, {file.floor_id, file.sha256})
  end

  defp upload_path(%Plug.Upload{path: path}) when is_binary(path), do: {:ok, path}
  defp upload_path(_upload), do: Storage.upload_error("is required")

  defp validate_upload_size(path) do
    case Storage.check_size(path) do
      :ok -> :ok
      {:error, :efbig} -> Storage.size_error()
    end
  end

  def with_uploads(_floor_id, [], record), do: record.({[], fn _ -> :ok end})

  def with_uploads(floor_id, uploads, record) do
    {backend, config} = Storage.backend()
    backend.with_uploads(floor_id, uploads, config, record)
  end

  # Record Files only as part of the caller's authorized transaction.
  def register_uploads(floor_id, {uploads, publish}) do
    Storage.map_uploads(uploads, fn upload ->
      with :ok <- publish.(upload) do
        file = register_file(floor_id, upload.metadata, upload[:content_type])
        {:ok, {upload, file}}
      end
    end)
  end

  defp with_upload(floor_id, path, content_type, record) do
    case with_uploads(floor_id, [%{path: path, content_type: content_type}], record) do
      {:error, {:upload, _, %Elixir.File.Error{reason: :efbig}}} -> Storage.size_error()
      {:error, {:upload, _, error}} -> raise error
      result -> result
    end
  end
end
