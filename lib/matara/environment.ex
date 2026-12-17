defmodule Matara.Environment do
  @moduledoc """
  The environment Matara's process runs in. `data_dir/0` is the directory of
  Matara's data on disk. `iex?/0` is true in an IEx session,
  where Matara follows no events and runs no jobs. `sandbox?/0` is true when
  the Repo uses the SQL sandbox of the tests.
  """

  def iex?, do: Code.ensure_loaded?(IEx) and IEx.started?()

  def sandbox?, do: Matara.Repo.config()[:pool] == Ecto.Adapters.SQL.Sandbox

  def data_dir do
    Path.expand(
      System.get_env("MATARA_DATA_DIR") || System.get_env("MATARA_FILES_DIR") || "matara-data"
    )
  end
end
