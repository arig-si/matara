defmodule MataraWeb.Rest.V1.SkillController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.FileOperations, only: [key: 0, skill: 0]
  import MataraWeb.Rest.FileTransfer, only: [parse_upload: 2]

  alias Matara.{Input, Revisions}
  alias MataraWeb.Rest.{Errors, FileOperations, FileTransfer, Operations}

  plug :parse_upload when action == :create

  def action(conn, _opts) do
    case Input.parse_uuid(conn.path_params["id"]) do
      {:ok, id} -> apply(__MODULE__, action_name(conn), [conn, conn.assigns.current_scope, id])
      :error -> Errors.invalid(conn, %{id: ["is invalid"]})
    end
  end

  def index(conn, scope, id),
    do: respond(conn, Revisions.list_skills(scope, id, page_params(conn.query_params)))

  def create(conn, scope, id) do
    name = Map.get(conn.body_params, "name")
    file = Map.get(conn.body_params, "file")
    respond(conn, Revisions.put_skill(scope, id, name, file), :created)
  end

  def show(conn, scope, id) do
    name = conn.path_params["name"]
    FileTransfer.send_download(conn, Revisions.get_skill(scope, id, name), name <> ".tar.gz")
  end

  def delete(conn, scope, id),
    do: respond(conn, Revisions.delete_skill(scope, id, conn.path_params["name"]))

  def open_api_operation(:index),
    do: FileOperations.page(:list_skills, skill(), key())

  def open_api_operation(:create) do
    properties = %{file: FileOperations.binary(), name: key()}

    FileOperations.upload(:put_skill, skill(), properties)
    |> Map.put(
      :description,
      "Adds a tar.gz Skill with a top-level SKILL.md, at most 1,000 entries and 32 MiB decompressed."
    )
  end

  def open_api_operation(:show),
    do: FileOperations.download(:download_skill, :name, key(), "application/gzip")

  def open_api_operation(:delete) do
    parameter = Operations.path_parameter(:name, key(), "Skill name")

    response =
      Operations.json_response("OK", MataraWeb.Rest.Schemas.data_schema(skill()))

    FileOperations.build(:delete_skill, [parameter], 200, response)
    |> Map.put(:description, "Deletes an unused Skill from an editable Revision.")
  end
end
