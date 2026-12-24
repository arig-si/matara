defmodule EventSourcing.Sandbox do
  @moduledoc "Gives each test its own partitions when the repo uses `Ecto.Adapters.SQL.Sandbox`."

  def partition(repo, partition) do
    if repo.config()[:pool] == Ecto.Adapters.SQL.Sandbox do
      %{rows: [[transaction]]} = repo.query!("SELECT pg_current_xact_id()::text")
      "#{partition}:#{transaction}"
    else
      partition
    end
  end
end
