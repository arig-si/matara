defmodule Matara.EventStore do
  @moduledoc false
  use EventSourcing.EventStore, repo: Matara.Repo

  def run_in_sandbox(subscriber) do
    %{rows: [[transaction]]} = repo().query!("SELECT pg_current_xact_id()::text")
    run_subscriber(%{subscriber | name: "#{subscriber.name}:#{transaction}"})
  end
end
