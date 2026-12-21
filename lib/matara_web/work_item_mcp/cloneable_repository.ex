defmodule MataraWeb.WorkItemMcp.CloneableRepository do
  @moduledoc false

  import MataraWeb.OpenApiRender, only: [render: 2]

  alias Matara.OpenApiSchema.RepositoryResponse
  alias MataraWeb.Endpoint
  alias MataraWeb.GitController

  def render(repository) do
    repository
    |> render(RepositoryResponse)
    |> Map.put("clone_url", GitController.clone_url(repository, Endpoint.runner_url()))
  end
end
