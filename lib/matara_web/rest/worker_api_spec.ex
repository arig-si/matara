defmodule MataraWeb.Rest.WorkerApiSpec do
  @moduledoc false
  @behaviour OpenApiSpex.OpenApi

  @impl true
  def spec, do: MataraWeb.Rest.ApiSpec.build("Matara Worker API", "/worker/v1/")
end
