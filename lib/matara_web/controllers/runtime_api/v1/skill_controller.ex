defmodule MataraWeb.RuntimeApi.V1.SkillController do
  use MataraWeb.Rest.Controller

  import MataraWeb.Rest.FileOperations, only: [key: 0]

  alias Matara.Runtime
  alias MataraWeb.Rest.FileOperations
  alias MataraWeb.Rest.FileTransfer
  alias MataraWeb.Rest.Operations

  def show(conn, scope, _params) do
    name = conn.path_params["name"]

    with {:ok, file} <- Runtime.get_runner_skill_file(scope, scope.subject_id, name) do
      file = %{file | media_type: "application/gzip"}
      FileTransfer.send_download(conn, {:ok, file}, name <> ".tar.gz")
    end
  end

  def open_api_operation(:show) do
    download =
      FileOperations.download(:download_runner_skill, :name, key(), "application/gzip")

    %{
      download
      | parameters: [Operations.path_parameter(:name, key(), "Skill name")],
        responses: Map.delete(download.responses, 406)
    }
  end
end
