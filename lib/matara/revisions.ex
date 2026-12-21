defmodule Matara.Revisions do
  @moduledoc """
  The configuration held by a Revision.
  """

  @behaviour Bodyguard.Policy

  alias Matara.Revisions.Queries
  alias Matara.Revisions.UseCases

  defdelegate authorize(action, scope, params), to: Matara.Revisions.Policy

  defdelegate station_names(station_ids), to: UseCases.Stations
  defdelegate station_launch_details(station_ids), to: UseCases.Stations, as: :launch_details

  defdelegate find_station_id_for_handoff(revision_id, parent_station_id, target),
    to: UseCases.Stations

  defdelegate find_top_root_station_id(revision_id), to: UseCases.Stations
  defdelegate check_extension_references(revision_id), to: UseCases.Stations
  defdelegate check_secret_references(floor_id, revision_id), to: UseCases.Stations

  defdelegate revision_topology(revision_id), to: UseCases.Revisions
  defdelegate revision_numbers(revision_ids), to: UseCases.Revisions
  defdelegate revision_counts(floor_ids), to: UseCases.Revisions
  defdelegate station_counts(revision_ids), to: UseCases.Stations

  defdelegate select_profile(revision_id, station_id, name), to: UseCases.Profiles
  defdelegate selected_profile(profiles, name), to: Queries.Profiles

  defdelegate create_first_revision(scope, floor), to: UseCases.Revisions
  defdelegate get_revision!(scope, id), to: UseCases.Revisions
  defdelegate fetch_revision(scope, id), to: UseCases.Revisions
  defdelegate handoff_rounds(scope, revision_id), to: UseCases.Revisions
  defdelegate list_revisions(scope, floor_id, page), to: UseCases.Revisions
  defdelegate update_revision(scope, id, attrs), to: UseCases.Revisions

  defdelegate list_floor_revisions(scope, floor_id, selected_number, limit), to: UseCases.Contents
  defdelegate read_revision_contents(scope, floor_id, number), to: UseCases.Contents

  defdelegate fork_revision(scope, id), to: UseCases.Fork

  defdelegate freeze_for_order(scope, floor_id, revision_id), to: UseCases.Freeze

  defdelegate list_groups(scope, revision_id, page), to: UseCases.StationGroups
  defdelegate get_group!(scope, id), to: UseCases.StationGroups
  defdelegate create_group(scope, attrs), to: UseCases.StationGroups
  defdelegate update_group(scope, group, attrs), to: UseCases.StationGroups
  defdelegate delete_group(scope, group), to: UseCases.StationGroups

  defdelegate list_stations(scope, revision_id, page), to: UseCases.Stations
  defdelegate get_station!(scope, id), to: UseCases.Stations
  defdelegate create_station(scope, attrs), to: UseCases.Stations
  defdelegate update_station(scope, station, attrs), to: UseCases.Stations
  defdelegate delete_station(scope, station), to: UseCases.Stations
  defdelegate list_extension_references(scope, revision_id, page), to: UseCases.Stations
  defdelegate list_secret_references(scope, revision_id, page), to: UseCases.Stations
  defdelegate agent_configuration(scope, station_id, profile_name), to: UseCases.Stations
  defdelegate fetch_runtime_station(scope, id), to: UseCases.Stations
  defdelegate fetch_runner_station(scope, station_id, profile_name), to: UseCases.Stations
  defdelegate list_handoff_destinations(scope, station_id), to: UseCases.Stations
  defdelegate station_mcp_server(scope, station_id, name), to: UseCases.Stations

  defdelegate get_skill!(scope, revision_id, name), to: UseCases.Skills
  defdelegate get_skill_file!(scope, skill), to: UseCases.Skills
  defdelegate create_skill(scope, attrs), to: UseCases.Skills
  defdelegate delete_skill(scope, skill), to: UseCases.Skills
  defdelegate list_skills(scope, revision_id, page), to: UseCases.Skills
  defdelegate station_setup(scope, station_id), to: UseCases.Skills
  defdelegate station_skill_file(scope, station_id, name), to: UseCases.Skills
  defdelegate delete_floor_skills(scope, floor_id), to: UseCases.Skills
end
