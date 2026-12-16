defmodule MataraWeb.Rest.V1.SkillController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.FileOperations, only: [key: 0, skill: 0]
  import MataraWeb.Rest.FileTransfer, only: [parse_upload: 2]

  alias Matara.Input
  alias Matara.Revisions
  alias MataraWeb.Rest.Errors
  alias MataraWeb.Rest.FileOperations
  alias MataraWeb.Rest.FileTransfer
  alias MataraWeb.Rest.Operations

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
    revision = Revisions.get_revision!(scope, id)

    attrs = %{
      "revision_id" => revision.id,
      "name" => Map.get(conn.body_params, "name"),
      "file" => Map.get(conn.body_params, "file")
    }

    with {:ok, skill} <- Revisions.create_skill(scope, attrs) do
      file = Revisions.get_skill_file!(scope, skill)
      conn |> put_status(:created) |> render(:show, skill: skill, file: file)
    end
  end

  def show(conn, scope, id) do
    name = conn.path_params["name"]
    skill = Revisions.get_skill!(scope, id, name)
    file = %{Revisions.get_skill_file!(scope, skill) | media_type: "application/gzip"}
    FileTransfer.send_download(conn, {:ok, file}, name <> ".tar.gz")
  end

  def delete(conn, scope, id) do
    skill = Revisions.get_skill!(scope, id, conn.path_params["name"])
    # Deleting the Skill removes its File, so the File is read first.
    file = Revisions.get_skill_file!(scope, skill)

    with {:ok, skill} <- Revisions.delete_skill(scope, skill),
         do: render(conn, :show, skill: skill, file: file)
  end

  def open_api_operation(:index),
    do: FileOperations.page(:list_skills, [FileOperations.revision_id()], skill(), key())

  def open_api_operation(:create) do
    properties = %{file: FileOperations.binary(), name: key()}

    :put_skill
    |> FileOperations.upload([FileOperations.revision_id()], skill(), properties)
    |> Map.put(
      :description,
      "Adds a tar.gz Skill with a top-level SKILL.md, at most 1,000 entries and 32 MiB decompressed."
    )
  end

  def open_api_operation(:show) do
    parameters = [
      FileOperations.revision_id(),
      Operations.path_parameter(:name, key(), "Identifier")
    ]

    FileOperations.download(:download_skill, parameters, "application/gzip")
  end

  def open_api_operation(:delete) do
    parameter = Operations.path_parameter(:name, key(), "Skill name")

    response =
      Operations.json_response("OK", MataraWeb.Rest.Schemas.data_schema(skill()))

    :delete_skill
    |> FileOperations.build([FileOperations.revision_id(), parameter], 200, response)
    |> Map.put(:description, "Deletes an unused Skill from an editable Revision.")
  end
end
