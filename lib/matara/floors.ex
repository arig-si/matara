defmodule Matara.Floors do
  @moduledoc """
  Floor and Revision configuration, including the snapshot used for Work Orders.
  """

  import Ecto.Query

  import Ecto.Changeset

  alias Matara.{Accounts, Repo}
  alias Matara.Accounts.Scope

  alias Matara.Floors.{
    Extension,
    Extensions,
    Files,
    Floor,
    MCPServers,
    Profile,
    Revision,
    Skills,
    Station,
    StationGroup
  }

  alias Matara.Work.{Input, Item, Order, Page}

  @topic "floors"
  # Station writes can carry authored setup scripts.
  @station_write_options [log: false, telemetry_event: nil]

  defdelegate put_skill(scope, revision_id, name, upload), to: Skills
  defdelegate delete_skill(scope, revision_id, name), to: Skills
  defdelegate list_skills(scope, revision_id, page), to: Skills
  defdelegate get_skill(scope, revision_id, name), to: Skills
  defdelegate station_setup(scope, station_id), to: Skills
  defdelegate validate_skill_names(revision_id, names), to: Skills
  defdelegate copy_skills(source_revision_id, fork_revision_id), to: Skills

  defdelegate put_file(scope, floor_id, upload), to: Files
  defdelegate list_files(scope, floor_id, page), to: Files
  defdelegate get_file(scope, floor_id, sha256), to: Files
  defdelegate file_readable?(scope, floor_id, sha256), to: Files
  defdelegate stream_file(file, acc, receive_chunk), to: Files
  defdelegate record_files(floor_id, batch), to: Files
  defdelegate file_metadata_by_digest(floor_id, digests), to: Files

  @doc "Whether the Floor has a File with the digest, for a caller that has authorized access."
  def file_exists?(floor_id, sha256), do: Files.file_exists?(floor_id, sha256)

  def subscribe, do: Phoenix.PubSub.subscribe(Matara.PubSub, @topic)
  def notify_change, do: Phoenix.PubSub.broadcast(Matara.PubSub, @topic, :floors_changed)

  def list_floors(scope, page) do
    with {:ok, scope} <- Accounts.refresh_scope(scope),
         :ok <- authorize(scope, :list_floors) do
      query =
        from floor in visible_floors(scope),
          as: :floor,
          left_join: revision in Revision,
          on: revision.id == floor.default_revision_id,
          select: %{
            id: floor.id,
            name: floor.name,
            top_group_name: floor.top_group_name,
            default_revision_id: floor.default_revision_id,
            default_revision_number: revision.number
          }

      query =
        case scope do
          %Scope{kind: :runner} ->
            visible =
              from revision in visible_revisions(scope),
                where: revision.floor_id == parent_as(:floor).id,
                select: revision.id

            select_merge(query, %{revision_id: subquery(visible)})

          _scope ->
            query
        end

      Page.list(query, :id, page, &visible_floor_projection(&1, scope))
    end
  end

  def create_floor(scope, attrs) do
    transact_change(fn ->
      with {:ok, scope} <- Accounts.refresh_scope(scope),
           :ok <- authorize(scope, :create_floor),
           {:ok, floor} <- %Floor{} |> Floor.create_changeset(attrs) |> Repo.insert(),
           {:ok, revision} <- Repo.insert(%Revision{floor_id: floor.id, number: 1}),
           {:ok, _group} <-
             Repo.insert(%StationGroup{revision_id: revision.id, name: floor.top_group_name}),
           {:ok, floor} <- floor |> change(default_revision_id: revision.id) |> Repo.update() do
        {:ok, floor_projection(floor, revision.number)}
      end
    end)
  end

  def rename_floor(scope, id, attrs) do
    with_locked_floor(scope, :rename_floor, id, fn floor ->
      changeset = Floor.update_changeset(floor, attrs)

      with {:ok, candidate} <- apply_action(changeset, :validate),
           {:ok, revision} <- fetch(revisions_of(id), candidate.default_revision_id),
           :ok <- check_default_selection(attrs, revision),
           {:ok, floor} <- Repo.update(changeset) do
        {:ok, floor_projection(floor, revision.number)}
      end
    end)
  end

  defp check_default_selection(attrs, revision) do
    if Map.has_key?(attrs, "default_revision_id") or Map.has_key?(attrs, :default_revision_id) do
      with {:ok, _station_id} <- top_root(revision.id), do: :ok
    else
      :ok
    end
  end

  @doc """
  Deletes an unused Floor. From then on no query sees it, but its name stays taken
  until `hard_delete_floors/1` removes it.
  """
  def delete_floor(scope, id) do
    with_locked_floor(scope, :delete_floor, id, fn floor ->
      with :ok <- floor_unused(id),
           {:ok, revision} <- fetch(revisions_of(id), floor.default_revision_id),
           {:ok, floor} <- floor |> change(deleted_at: DateTime.utc_now()) |> Repo.update() do
        {:ok, floor_projection(floor, revision.number)}
      end
    end)
  end

  @hard_delete_after_hours 12

  @doc """
  Removes the Floors deleted at least #{@hard_delete_after_hours} hours ago: for each, its
  Floor Files and Skills with their Files, then the Floor.

  Each step commits on its own, so the next call finishes an interrupted one. Returns the
  ids of the Floors it removed, or the first error after trying every Floor.
  """
  def hard_delete_floors(scope) do
    with :ok <- authorize(scope, :hard_delete_floors) do
      cutoff = DateTime.add(DateTime.utc_now(), -@hard_delete_after_hours, :hour)

      ids =
        Repo.all(
          from floor in deleted_floors(),
            where: floor.deleted_at <= ^cutoff,
            order_by: floor.deleted_at,
            select: floor.id
        )

      results = Enum.map(ids, &hard_delete_floor(&1, 3))

      case Enum.find(results, &match?({:error, _}, &1)) do
        nil -> {:ok, for({:ok, id} <- results, do: id)}
        error -> error
      end
    end
  end

  defp hard_delete_floor(id, attempts) do
    with :ok <- delete_held_files(id, &Files.delete_floor_files/1),
         :ok <- delete_held_files(id, &Skills.delete_floor_skills/1) do
      case with_deleted_floor(id, fn floor ->
             with :ok <- floor_empty(id), {:ok, _floor} <- Repo.delete(floor), do: {:ok, id}
           end) do
        {:error, :pending} when attempts > 1 -> hard_delete_floor(id, attempts - 1)
        {:error, :pending} -> {:error, :conflict}
        result -> result
      end
    end
  end

  defp delete_held_files(id, delete_owners) do
    with {:ok, file_ids} <- with_deleted_floor(id, fn _floor -> {:ok, delete_owners.(id)} end) do
      Files.delete_files(file_ids)
    end
  end

  defp with_deleted_floor(id, fun) do
    Repo.transact(fn ->
      with {:ok, floor} <- fetch(lock(deleted_floors(), "FOR UPDATE"), id), do: fun.(floor)
    end)
  end

  defp floor_unused(id) do
    used? =
      Repo.exists?(
        from order in Order,
          join: revision in ^revisions_of(id),
          on: order.revision_id == revision.id
      )

    if used?, do: {:error, :conflict}, else: :ok
  end

  defp floor_empty(id) do
    if Files.floor_files?(id) or Skills.floor_skills?(id), do: {:error, :pending}, else: :ok
  end

  defp with_locked_floor(scope, action, id, fun) do
    transact_change(fn ->
      with {:ok, scope} <- Accounts.refresh_scope(scope),
           {:ok, _floor} <- fetch(visible_floors(scope), id),
           :ok <- authorize(scope, action),
           {:ok, floor} <- lock_floor(id, :update),
           {:ok, scope} <- Accounts.refresh_scope(scope),
           :ok <- authorize(scope, action) do
        fun.(floor)
      end
    end)
  end

  def get_revision(scope, id) do
    with {:ok, scope} <- Accounts.refresh_scope(scope),
         :ok <- authorize(scope, :get_revision),
         {:ok, revision} <- fetch(visible_revisions(scope), id) do
      {:ok, revision_projection(revision)}
    end
  end

  def authorize_file(scope, floor_id, access) when access in [:read, :write] do
    with {:ok, scope} <- Accounts.refresh_scope(scope),
         {:ok, _floor} <- fetch(visible_floors(scope), floor_id),
         do: authorize(scope, file_action(access))
  end

  defp file_action(:read), do: :read_file
  defp file_action(:write), do: :write_file

  def list_revisions(scope, floor_id, page) do
    with {:ok, scope} <- Accounts.refresh_scope(scope),
         :ok <- authorize(scope, :list_revisions),
         {:ok, _floor} <- fetch(visible_floors(scope), floor_id) do
      query = from rev in visible_revisions(scope), where: rev.floor_id == ^floor_id
      Page.list(query, :id, page, &revision_projection/1)
    end
  end

  def update_revision(scope, id, attrs) do
    change_revision(scope, :update_revision, id, fn revision ->
      with {:ok, revision} <- revision |> Revision.changeset(attrs) |> Repo.update() do
        {:ok, revision_projection(revision)}
      end
    end)
  end

  def fork_revision(scope, id) do
    with_locked_revision(scope, :fork_revision, id, fn source ->
      config = Map.take(source, [:floor_id, :runtime, :handoff_rounds, :load_on_start])
      next_number = Repo.aggregate(revisions_of(source.floor_id), :max, :number) + 1
      fork = struct(Revision, Map.put(config, :number, next_number))

      with :ok <- validate_revision_profiles(source.id),
           {:ok, fork} <- Repo.insert(fork),
           :ok <- copy_skills(source.id, fork.id) do
        clone_topology(source.id, fork.id)
        {:ok, revision_projection(fork)}
      end
    end)
  end

  def list_groups(scope, revision_id, page) do
    list_topology(scope, :list_groups, revision_id, page, StationGroup, :parent_group_id, fn
      group, _scope ->
        {:ok, group_projection(group)}
    end)
  end

  def create_group(scope, revision_id, attrs) do
    change_revision(scope, :create_group, revision_id, fn revision ->
      %StationGroup{revision_id: revision.id}
      |> StationGroup.create_changeset(attrs)
      |> save_group(&Repo.insert/1)
    end)
  end

  def update_group(scope, id, attrs) do
    mutate_topology(scope, :update_group, StationGroup, id, fn group, _revision ->
      group |> StationGroup.update_changeset(attrs) |> save_group(&Repo.update/1)
    end)
  end

  def delete_group(scope, id) do
    mutate_topology(scope, :delete_group, StationGroup, id, fn group, _revision ->
      with :ok <- group_deletable(group),
           {:ok, deleted} <- Repo.delete(group) do
        {:ok, group_projection(deleted)}
      end
    end)
  end

  defp group_deletable(%StationGroup{parent_group_id: nil}), do: {:error, :conflict}

  defp group_deletable(group) do
    if Repo.exists?(from row in StationGroup, where: row.parent_group_id == ^group.id) or
         Repo.exists?(from row in Station, where: row.group_id == ^group.id) do
      {:error, :conflict}
    else
      :ok
    end
  end

  defp save_group(changeset, save) do
    with {:ok, candidate} <- apply_action(changeset, :validate),
         :ok <- check_parent(changeset.data, candidate.parent_group_id),
         :ok <- check_root(candidate),
         {:ok, saved} <- save.(changeset) do
      {:ok, group_projection(saved)}
    end
  end

  defp check_parent(%StationGroup{parent_group_id: id, id: group_id}, id)
       when not is_nil(group_id), do: :ok

  defp check_parent(%StationGroup{id: group_id, parent_group_id: old_parent}, parent_id)
       when not is_nil(group_id) and (is_nil(old_parent) or is_nil(parent_id)),
       do: {:error, :conflict}

  defp check_parent(group, parent_id) do
    groups = in_revision(StationGroup, group.revision_id)

    with {:ok, parent} <- fetch(groups, parent_id) do
      if ancestor?(groups, parent, group.id), do: {:error, :conflict}, else: :ok
    end
  end

  defp ancestor?(_groups, %{id: id}, id), do: true
  defp ancestor?(_groups, %{parent_group_id: nil}, _id), do: false

  defp ancestor?(groups, %{parent_group_id: parent_id}, id),
    do: ancestor?(groups, Repo.get!(groups, parent_id), id)

  defp check_root(%StationGroup{id: nil, root_station_id: nil}), do: :ok

  defp check_root(%StationGroup{root_station_id: nil} = group) do
    if Repo.exists?(from row in Station, where: row.group_id == ^group.id),
      do: {:error, :conflict},
      else: :ok
  end

  defp check_root(group) do
    with {:ok, station} <- fetch(in_revision(Station, group.revision_id), group.root_station_id) do
      if station.group_id == group.id, do: :ok, else: {:error, :conflict}
    end
  end

  def list_stations(scope, revision_id, page) do
    list_topology(scope, :list_stations, revision_id, page, Station, :group_id, &loaded_station/2)
  end

  defp list_topology(scope, action, revision_id, page, schema, parent_key, project) do
    with {:ok, scope} <- Accounts.refresh_scope(scope),
         :ok <- authorize(scope, action),
         {:ok, revision} <- fetch(visible_revisions(scope), revision_id) do
      schema
      |> in_revision(revision.id)
      |> Page.list_siblings(parent_key, page, &Function.identity/1)
      |> Page.map(&project.(&1, scope))
    end
  end

  def runner_station(scope, id) do
    with :ok <- authorize(scope, :runner_station), do: fetch_runner_station(scope, id)
  end

  defp fetch_runner_station(scope, id) do
    with {:ok, %Scope{station_id: ^id} = scope} <- Accounts.refresh_scope(scope),
         {:ok, station} <- fetch(Station, id),
         {:ok, revision} <- fetch(visible_revisions(scope), station.revision_id) do
      {:ok, station, revision}
    else
      {:ok, _scope} -> {:error, :not_found}
      {:error, _} = error -> error
    end
  end

  @doc "Resolves a declared MCP server for the bearer’s assigned Work Item."
  def mcp_server_for_runner(scope, item_id, name) do
    with :ok <- authorize(scope, :resolve_mcp_server),
         {:ok, %Scope{subject_id: ^item_id} = scope} <- Accounts.refresh_scope(scope),
         {:ok, station, %Revision{frozen: true} = revision} <-
           fetch_runner_station(scope, scope.station_id),
         %{"url" => url, "headers" => headers} <-
           Enum.find(station.mcp_servers, &(&1["name"] == name)) do
      {:ok, %{floor_id: revision.floor_id, url: url, headers: headers}}
    else
      {:error, _} = error -> error
      _ -> {:error, :not_found}
    end
  end

  @doc "Resolves the current registration for an Extension declared by the pinned Station."
  def extension_for_runner(scope, item_id, identifier) do
    with :ok <- authorize(scope, :resolve_extension),
         true <- Extension.identifier?(identifier),
         {:ok, %Scope{subject_id: ^item_id, station_id: station_id, run: run}} <-
           Accounts.refresh_scope(scope),
         {:ok, assignment} <- extension_assignment(item_id, station_id),
         {:ok, station_data} <- extension_declaration(assignment, identifier),
         {:ok, context} <- extension_context(assignment, run),
         {:ok, registration} <- Extensions.resolve(identifier) do
      {:ok, Map.merge(registration, %{context: context, station_data: station_data})}
    else
      {:error, _} = error -> error
      _ -> {:error, :not_found}
    end
  end

  defp extension_assignment(item_id, station_id) do
    assignment =
      Repo.one(
        from item in Item,
          where: item.id == ^item_id and item.station_id == ^station_id,
          join: order in Order,
          on: order.id == item.order_id,
          join: revision in Revision,
          on: revision.id == order.revision_id and revision.frozen,
          join: station in Station,
          on: station.id == item.station_id and station.revision_id == revision.id,
          # Names the Floor of an existing Work Order, so it reads Floor unfiltered.
          join: floor in Floor,
          on: floor.id == revision.floor_id,
          select: %{
            state: item.state,
            extensions: station.extensions,
            context: %{
              "floor_id" => floor.id,
              "floor_name" => floor.name,
              "revision_id" => revision.id,
              "revision_number" => revision.number,
              "station_id" => station.id,
              "station_name" => station.name,
              "work_order_id" => order.id,
              "work_item_id" => item.id
            }
          }
      )

    case assignment do
      nil -> {:error, :not_found}
      data -> if Item.final?(data), do: {:error, :item_ended}, else: {:ok, data}
    end
  end

  defp extension_declaration(assignment, identifier) do
    case Map.fetch(assignment.extensions, identifier) do
      :error -> {:error, :undeclared_extension}
      {:ok, _} = declared -> declared
    end
  end

  defp extension_context(assignment, run) when is_integer(run),
    do: {:ok, Map.put(assignment.context, "run", run)}

  defp extension_context(_assignment, nil) do
    {:error, {:rule, "The runner token has no assigned launch generation. No request was sent."}}
  end

  @doc false
  def mcp_secret_references(revision_id) do
    stations =
      from(station in in_revision(Station, revision_id),
        select: {station.name, station.mcp_servers}
      )

    for {station, servers} <- Repo.all(stations),
        %{"headers" => headers} <- servers,
        {_header, %{"secret" => name}} <- headers,
        into: MapSet.new() do
      {station, name}
    end
    |> Enum.sort()
  end

  def agent_configuration(scope, station_id, profile_name) do
    with :ok <- authorize(scope, :agent_configuration),
         {:ok, station, revision} <- fetch_runner_station(scope, station_id),
         {:ok, group} <- fetch(in_revision(StationGroup, revision.id), station.group_id),
         {:ok, profile} <- selected_profile(station.profiles, profile_name) do
      peers = station |> destinations(group) |> order_by([peer], [peer.position, peer.id])

      {:ok,
       %{
         floor_id: revision.floor_id,
         handoff_rounds: revision.handoff_rounds,
         station: assigned_station(station, profile),
         profile: profile,
         stations: Enum.map(Repo.all(peers), &station_projection(&1, scope))
       }}
    end
  end

  defp assigned_station(station, profile) do
    servers =
      if profile && MCPServers.supported_harness?(profile.harness) do
        Enum.map(station.mcp_servers, &%{name: &1["name"]})
      else
        []
      end

    station
    |> Map.take([:id, :name, :title, :job, :prompt])
    |> Map.put(:mcp_servers, servers)
  end

  @doc false
  def selected_profile(profiles, name) do
    case Enum.find(profiles, &(&1.name == name)) do
      nil ->
        {:ok, nil}

      profile ->
        with :ok <- Profile.validate_settings(profile) do
          {:ok, Map.take(profile, [:name, :harness, :model, :effort, :harness_settings])}
        end
    end
  end

  def create_station(scope, revision_id, attrs) do
    change_revision(scope, :create_station, revision_id, fn revision ->
      save_station(
        %Station{revision_id: revision.id},
        attrs,
        &Repo.insert(&1, @station_write_options)
      )
    end)
  end

  def update_station(scope, id, attrs) do
    mutate_topology(scope, :update_station, Station, id, fn station, _revision ->
      save_station(station, attrs, &Repo.update(&1, @station_write_options))
    end)
  end

  def delete_station(scope, id) do
    mutate_topology(scope, :delete_station, Station, id, [lock_row: true], fn station, revision ->
      with :ok <- validate_profiles(station.profiles),
           :ok <- remove_root(station, revision),
           {:ok, deleted} <- Repo.delete(station) do
        {:ok, station_projection(deleted)}
      end
    end)
  end

  defp mutate_topology(scope, action, schema, id, opts \\ [], fun) do
    with {:ok, scope} <- Accounts.refresh_scope(scope),
         {:ok, row} <- fetch(visible_topology(scope, schema), id) do
      change_revision(scope, action, row.revision_id, fn revision ->
        query = in_revision(schema, revision.id)
        query = if opts[:lock_row], do: lock(query, "FOR UPDATE"), else: query

        with {:ok, current_row} <- fetch(query, id), do: fun.(current_row, revision)
      end)
    end
  end

  defp remove_root(station, revision) do
    group = Repo.get!(StationGroup, station.group_id)
    floor = Repo.get!(floors(), revision.floor_id)

    cond do
      group.root_station_id != station.id ->
        :ok

      Repo.exists?(
        from row in Station, where: row.group_id == ^group.id and row.id != ^station.id
      ) ->
        {:error, :conflict}

      floor.default_revision_id == revision.id and complete?(revision.id) ->
        {:error, :conflict}

      true ->
        with {:ok, _group} <- group |> change(root_station_id: nil) |> Repo.update(), do: :ok
    end
  end

  @doc """
  Resolves the selected or Default Revision and freezes it in the transaction
  that inserts the Work Order, root and initial History.
  """
  def freeze_for_order(scope, floor_id, revision_id) do
    if Repo.in_transaction?(), do: freeze(scope, floor_id, revision_id), else: {:error, :conflict}
  end

  defp freeze(scope, floor_id, revision_id) do
    with {:ok, scope} <- Accounts.refresh_scope(scope),
         {:ok, _floor} <- fetch(visible_floors(scope), floor_id),
         :ok <- authorize(scope, :freeze_for_order),
         {:ok, floor} <- lock_floor(floor_id, :update),
         {:ok, revision} <-
           fetch(
             lock(revisions_of(floor.id), "FOR UPDATE"),
             revision_id || floor.default_revision_id
           ),
         {:ok, scope} <- Accounts.refresh_scope(scope),
         :ok <- authorize(scope, :freeze_for_order),
         {:ok, station_id} <- top_root(revision.id),
         :ok <- validate_revision_profiles(revision.id),
         {:ok, _frozen} <- persist_freeze(revision) do
      {:ok, %{floor_id: floor.id, revision_id: revision.id, station_id: station_id}}
    end
  end

  defp validate_revision_profiles(revision_id) do
    Station
    |> in_revision(revision_id)
    |> order_by([station], station.id)
    |> select([station], station.profiles)
    |> Repo.all()
    |> List.flatten()
    |> validate_profiles()
  end

  defp validate_profiles(profiles) do
    Enum.reduce_while(profiles, :ok, fn profile, :ok ->
      case Profile.validate_settings(profile) do
        :ok -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp complete?(revision_id) do
    groups = in_revision(StationGroup, revision_id)
    not Repo.exists?(from group in groups, where: is_nil(group.root_station_id))
  end

  defp top_root(revision_id) do
    groups = in_revision(StationGroup, revision_id)

    with true <- complete?(revision_id),
         station_id when not is_nil(station_id) <-
           Repo.one(
             from group in groups,
               where: is_nil(group.parent_group_id),
               select: group.root_station_id
           ) do
      {:ok, station_id}
    else
      _incomplete -> {:error, :conflict}
    end
  end

  defp persist_freeze(%Revision{frozen: true} = revision), do: {:ok, revision}

  defp persist_freeze(revision) do
    revision |> change(frozen: true) |> Repo.update()
  end

  def route_child(revision_id, parent_station_id, target) do
    with {:ok, parent} <- fetch(in_revision(Station, revision_id), parent_station_id),
         {:ok, group} <- fetch(in_revision(StationGroup, revision_id), parent.group_id) do
      peers = parent |> destinations(group) |> order_by([station], [station.position, station.id])
      route_destination(peers, revision_id, target)
    end
  end

  defp route_destination(peers, _revision_id, {:name, name}) do
    case Repo.one(where(peers, [station], station.name == ^name)) do
      nil ->
        destinations =
          case Repo.all(select(peers, [station], station.name)) do
            [] -> "you have no destinations"
            names -> "your destinations are #{Enum.join(names, ", ")}"
          end

        {:error, {:rule, "supplier must name a Station you send to, and #{destinations}."}}

      station ->
        {:ok, station.id}
    end
  end

  defp route_destination(peers, revision_id, {:id, id}) do
    with {:ok, station} <- fetch(in_revision(Station, revision_id), id) do
      route_destination(peers, revision_id, {:name, station.name})
    end
  end

  defp destinations(station, %{root_station_id: root_id} = group) when station.id == root_id do
    from peer in in_revision(Station, station.revision_id),
      join: target in StationGroup,
      on: target.id == peer.group_id,
      where:
        (peer.group_id == ^group.id and peer.id != ^station.id) or
          (target.parent_group_id == ^group.id and target.root_station_id == peer.id)
  end

  defp destinations(_station, _group), do: from(station in Station, where: false)

  def select_profile(revision_id, station_id, name) do
    with {:ok, station} <- fetch(in_revision(Station, revision_id), station_id) do
      case find_profile(station.profiles, name) do
        %{} = profile ->
          with :ok <- Profile.validate_settings(profile), do: {:ok, profile.name}

        nil when is_nil(name) ->
          {:ok, nil}

        nil ->
          names = Enum.map_join(station.profiles, ", ", & &1.name)
          available = if names == "", do: "none", else: names

          {:error,
           {:rule,
            "profile must name an available Profile at Station #{station.name} (#{available})."}}
      end
    end
  end

  defp find_profile(profiles, nil), do: Enum.find(profiles, & &1.recommended)
  defp find_profile(profiles, name), do: Enum.find(profiles, &(&1.name == name))

  def mutate_revision(scope, id, fun), do: change_revision(scope, :mutate_revision, id, fun)

  def mutable_revision(scope, id) do
    with {:ok, {_scope, revision}} <- revision_for_admin(scope, :mutable_revision, id),
         do: require_mutable(revision)
  end

  defp change_revision(scope, action, id, fun) do
    with_locked_revision(scope, action, id, fn revision ->
      with {:ok, revision} <- require_mutable(revision), do: fun.(revision)
    end)
  end

  defp require_mutable(%Revision{frozen: true}), do: {:error, :conflict}
  defp require_mutable(%Revision{} = revision), do: {:ok, revision}

  defp revision_for_admin(scope, action, id) do
    with {:ok, scope} <- Accounts.refresh_scope(scope),
         {:ok, revision} <- fetch(visible_revisions(scope), id),
         :ok <- authorize(scope, action) do
      {:ok, {scope, revision}}
    end
  end

  defp with_locked_revision(scope, action, id, fun) do
    transact_change(fn ->
      with {:ok, {scope, revision}} <- revision_for_admin(scope, action, id),
           {:ok, _floor} <- lock_floor(revision.floor_id, :update),
           {:ok, revision} <- fetch(lock(Revision, "FOR UPDATE"), id),
           {:ok, scope} <- Accounts.refresh_scope(scope),
           :ok <- authorize(scope, action) do
        fun.(revision)
      end
    end)
  end

  defp save_station(station, attrs, save) do
    changeset = Station.changeset(station, attrs)

    with {:ok, %{group_id: group_id}} <- apply_action(changeset, :validate),
         {:ok, group} <- fetch(in_revision(StationGroup, station.revision_id), group_id),
         :ok <- check_station_move(station, group_id),
         :ok <- validate_station_skills(changeset),
         {:ok, saved} <- save.(changeset),
         :ok <- set_first_root(group, saved.id) do
      {:ok, station_projection(saved)}
    end
  end

  defp set_first_root(%StationGroup{root_station_id: nil} = group, station_id) do
    with {:ok, _group} <- group |> change(root_station_id: station_id) |> Repo.update(), do: :ok
  end

  defp set_first_root(_group, _station_id), do: :ok

  defp check_station_move(%Station{group_id: group_id}, group_id), do: :ok
  defp check_station_move(%Station{id: nil}, _group_id), do: :ok

  defp check_station_move(station, _group_id) do
    group = Repo.get!(StationGroup, station.group_id)
    if group.root_station_id == station.id, do: {:error, :conflict}, else: :ok
  end

  defp validate_station_skills(changeset) do
    names = get_change(changeset, :skills, [])

    case validate_skill_names(changeset.data.revision_id, names) do
      :ok ->
        :ok

      {:error, name} ->
        changeset
        |> add_error(:skills, "contains an unknown Skill", name: name)
        |> apply_action(:validate)
    end
  end

  defp clone_topology(source_id, fork_id) do
    groups = Repo.all(from group in in_revision(StationGroup, source_id), order_by: group.id)
    by_parent = Enum.group_by(groups, & &1.parent_group_id)
    group_ids = clone_groups(by_parent, nil, nil, fork_id, %{})

    stations = Repo.all(from station in in_revision(Station, source_id), order_by: station.id)

    station_ids =
      Map.new(stations, fn station ->
        fields =
          Map.take(station, [
            :name,
            :title,
            :job,
            :prompt,
            :position,
            :skills,
            :mcp_servers,
            :extensions,
            :setup
          ])

        clone =
          struct(
            Station,
            Map.merge(fields, %{
              revision_id: fork_id,
              group_id: Map.fetch!(group_ids, station.group_id),
              profiles: Enum.map(station.profiles, &%{&1 | id: nil})
            })
          )
          |> Repo.insert!(@station_write_options)

        {station.id, clone.id}
      end)

    for group <- groups, not is_nil(group.root_station_id) do
      Repo.update_all(
        from(clone in StationGroup, where: clone.id == ^Map.fetch!(group_ids, group.id)),
        set: [root_station_id: Map.fetch!(station_ids, group.root_station_id)]
      )
    end
  end

  defp clone_groups(by_parent, source_parent_id, fork_parent_id, fork_id, ids) do
    Enum.reduce(Map.get(by_parent, source_parent_id, []), ids, fn group, ids ->
      clone =
        Repo.insert!(%StationGroup{
          revision_id: fork_id,
          name: group.name,
          position: group.position,
          parent_group_id: fork_parent_id
        })

      clone_groups(by_parent, group.id, clone.id, fork_id, Map.put(ids, group.id, clone.id))
    end)
  end

  @doc "Fetches the Floor with the id."
  def fetch_floor(id), do: fetch(floors(), id)

  @doc "Whether a Floor with the id exists."
  def floor_exists?(id), do: Repo.exists?(from floor in floors(), where: floor.id == ^id)

  @doc """
  Fetches the Floor with the id and locks its row until the transaction ends,
  `FOR UPDATE` with `:update` and `FOR KEY SHARE` with `:key_share`.
  """
  def lock_floor(id, :update), do: fetch(lock(floors(), "FOR UPDATE"), id)
  def lock_floor(id, :key_share), do: fetch(lock(floors(), "FOR KEY SHARE"), id)

  # Every query that decides whether a Floor exists or may be used starts here.
  # A deleted Floor does not exist; only `hard_delete_floors/1` reads it, through `deleted_floors/0`.
  defp floors, do: from(floor in Floor, where: is_nil(floor.deleted_at))

  defp deleted_floors, do: from(floor in Floor, where: not is_nil(floor.deleted_at))

  # Visibility says which Floors and Revisions exist for the caller.
  # `authorize/2` says what the caller may do with them.
  defp visible_floors(%Scope{kind: :runner} = scope) do
    revisions = from rev in visible_revisions(scope), select: rev.floor_id
    from floor in floors(), where: floor.id in subquery(revisions)
  end

  defp visible_floors(%Scope{kind: kind}) when kind in [:person, :runtime, :system], do: floors()

  defp visible_revisions(%Scope{kind: kind}) when kind in [:person, :runtime, :system] do
    floor_ids = from floor in floors(), select: floor.id
    from rev in Revision, where: rev.floor_id in subquery(floor_ids)
  end

  defp visible_revisions(%Scope{kind: :runner, station_id: id}) do
    revisions = from station in Station, where: station.id == ^id, select: station.revision_id
    from rev in Revision, where: rev.id in subquery(revisions)
  end

  defp visible_topology(scope, schema) do
    revisions = from rev in visible_revisions(scope), select: rev.id
    from row in schema, where: row.revision_id in subquery(revisions)
  end

  @reads [:list_revisions, :get_revision, :list_groups, :list_stations, :read_file]

  @runner_actions [:runner_station, :agent_configuration, :resolve_mcp_server, :resolve_extension]

  @admin_actions [
    :create_floor,
    :rename_floor,
    :delete_floor,
    :update_revision,
    :fork_revision,
    :mutate_revision,
    :mutable_revision,
    :create_group,
    :update_group,
    :delete_group,
    :create_station,
    :update_station,
    :delete_station
  ]

  @member_actions [:write_file, :freeze_for_order]

  # Whether the caller may perform the action; a refusal is always `:forbidden`.
  # Checks that depend on a fetched row stay with it. Callers that check a role run it after
  # the visibility fetch, so an id the caller cannot see stays `:not_found`.
  defp authorize(%Scope{kind: :system}, _action), do: :ok
  defp authorize(%Scope{kind: :runtime}, :list_floors), do: :ok
  defp authorize(%Scope{kind: :person}, :list_floors), do: :ok
  defp authorize(%Scope{kind: :runner}, :list_floors), do: :ok
  defp authorize(%Scope{kind: :person}, action) when action in @reads, do: :ok
  defp authorize(%Scope{kind: :runner}, action) when action in @reads, do: :ok
  defp authorize(%Scope{kind: :runner}, action) when action in @runner_actions, do: :ok

  defp authorize(%Scope{kind: :person} = scope, action) when action in @admin_actions,
    do: require_admin(scope)

  defp authorize(%Scope{kind: :person} = scope, action) when action in @member_actions,
    do: require_member(scope)

  defp authorize(_scope, _action), do: {:error, :forbidden}

  defp require_admin(scope) do
    if Scope.admin?(scope), do: :ok, else: {:error, :forbidden}
  end

  defp require_member(scope) do
    if Scope.member?(scope), do: :ok, else: {:error, :forbidden}
  end

  defp revisions_of(floor_id), do: from(rev in Revision, where: rev.floor_id == ^floor_id)

  defp in_revision(schema, revision_id) do
    from row in schema, where: row.revision_id == ^revision_id
  end

  defp fetch(query, id) do
    with {:ok, id} <- Input.parse_id(id),
         record when not is_nil(record) <- Repo.get(query, id) do
      {:ok, record}
    else
      _ -> {:error, :not_found}
    end
  end

  defp transact_change(fun) do
    outermost? = not Repo.in_transaction?()
    result = Repo.transact(fun)

    if outermost? and match?({:ok, _}, result), do: notify_change()
    result
  end

  defp visible_floor_projection(
         %{default_revision_id: default, revision_id: visible} = floor,
         %Scope{kind: :runner}
       )
       when default != visible,
       do: Map.drop(floor, [:default_revision_id, :default_revision_number])

  defp visible_floor_projection(floor, _scope), do: floor

  defp floor_projection(floor, default_number),
    do: %{
      id: floor.id,
      name: floor.name,
      top_group_name: floor.top_group_name,
      default_revision_id: floor.default_revision_id,
      default_revision_number: default_number
    }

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

  defp group_projection(group),
    do: Map.take(group, [:id, :revision_id, :name, :parent_group_id, :root_station_id, :position])

  defp loaded_station(station, %Scope{kind: :runner, station_id: station_id} = scope)
       when station.id != station_id,
       do: {:ok, station_projection(station, scope)}

  defp loaded_station(station, scope) do
    with :ok <- validate_profiles(station.profiles), do: {:ok, station_projection(station, scope)}
  end

  defp station_projection(station, %Scope{kind: :runner, station_id: station_id})
       when station.id != station_id do
    station
    |> station_topology()
    |> Map.delete(:prompt)
    |> Map.update!(:profiles, fn profiles ->
      Enum.map(profiles, &Map.delete(&1, :harness_settings))
    end)
  end

  defp station_projection(station, %Scope{kind: :runner}), do: station_topology(station)
  defp station_projection(station, _scope), do: station_projection(station)

  defp station_projection(station) do
    station
    |> station_topology()
    |> Map.merge(Map.take(station, [:mcp_servers, :extensions, :setup]))
  end

  defp station_topology(station) do
    station
    |> Map.take([:id, :revision_id, :group_id, :name, :title, :job, :prompt, :position, :skills])
    |> Map.put(:profiles, Enum.map(station.profiles, &profile_projection/1))
  end

  defp profile_projection(profile) do
    profile
    |> Map.from_struct()
    |> Map.delete(:id)
  end
end
