defmodule MataraWeb.Rest.ApiSpec do
  @moduledoc false
  @behaviour OpenApiSpex.OpenApi

  alias MataraWeb.Rest.Schemas
  alias OpenApiSpex.Components
  alias OpenApiSpex.Info
  alias OpenApiSpex.OpenApi
  alias OpenApiSpex.Paths
  alias OpenApiSpex.SecurityScheme

  @impl true
  def spec do
    %OpenApi{
      info: %Info{title: "Matara REST API", version: "1.0.0"},
      paths: Paths.from_router(MataraWeb.Router),
      components: %Components{
        schemas: Schemas.components(),
        securitySchemes: %{"bearer" => %SecurityScheme{type: "http", scheme: "bearer"}}
      },
      security: [%{"bearer" => []}]
    }
  end
end
