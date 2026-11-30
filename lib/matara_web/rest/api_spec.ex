defmodule MataraWeb.Rest.ApiSpec do
  @behaviour OpenApiSpex.OpenApi

  alias MataraWeb.Rest.Schemas
  alias OpenApiSpex.{Components, Info, OpenApi, Paths, SecurityScheme}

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
