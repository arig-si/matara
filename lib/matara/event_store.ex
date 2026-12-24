defmodule Matara.EventStore do
  @moduledoc false
  use EventSourcing.EventStore, repo: Matara.Repo

  def run_in_sandbox(subscriber), do: subscriber |> in_sandbox() |> run_subscriber()

  def in_sandbox(subscriber),
    do: %{subscriber | partition: sandbox_partition(subscriber.partition).name}

  def sandbox_partition(partition) do
    %{rows: [[transaction]]} = repo().query!("SELECT pg_current_xact_id()::text")
    name = "#{partition}:#{transaction}"
    {:ok, id} = create_partition(name)
    %{id: id, name: name}
  end
end
