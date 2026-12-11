defmodule Matara.Environment do
  @moduledoc """
  What kind of process Matara runs in. `iex?/0` is true in an IEx session,
  where Matara follows no events and runs no jobs. `sandbox?/0` is true when
  the Repo uses the SQL sandbox of the tests.
  """

  def iex?, do: Code.ensure_loaded?(IEx) and IEx.started?()

  def sandbox?, do: Matara.Repo.config()[:pool] == Ecto.Adapters.SQL.Sandbox
end
