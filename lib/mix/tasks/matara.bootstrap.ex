defmodule Mix.Tasks.Matara.Bootstrap do
  use Mix.Task

  alias MataraOps.Release

  @shortdoc "Create the first owner and print their login and bearer token"
  @moduledoc """
  Create the first owner after migrating the database.

      mix matara.bootstrap owner@example.com

  Sign in at `/users/log-in` with the printed email and password. Save the
  password and bearer token when the command displays them.
  """

  @impl true
  def run([email]) do
    Mix.Task.run("app.start")

    case Release.bootstrap_owner(email) do
      {:ok, credentials} -> Mix.shell().info(credentials)
      {:error, message} -> Mix.raise(message)
    end
  end

  def run(_args), do: Mix.raise("Usage: mix matara.bootstrap EMAIL")
end
