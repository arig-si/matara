defmodule MataraWeb.Rest.RuntimeApiSpec do
  @moduledoc false
  @behaviour OpenApiSpex.OpenApi

  @impl true
  def spec, do: MataraWeb.Rest.ApiSpec.build("Matara Runtime API", "/runtime/v1/")
end
