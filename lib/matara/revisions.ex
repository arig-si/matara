defmodule Matara.Revisions do
  @moduledoc """
  The configuration held by a Revision.
  """

  alias Matara.Revisions.{Skills, UseCases}

  defdelegate get_revision(scope, id), to: UseCases.Revisions
  defdelegate list_revisions(scope, floor_id, page), to: UseCases.Revisions
  defdelegate update_revision(scope, id, attrs), to: UseCases.Revisions

  defdelegate put_skill(scope, revision_id, name, upload), to: Skills
  defdelegate delete_skill(scope, revision_id, name), to: Skills
  defdelegate list_skills(scope, revision_id, page), to: Skills
  defdelegate get_skill(scope, revision_id, name), to: Skills
  defdelegate station_setup(scope, station_id), to: Skills
end
