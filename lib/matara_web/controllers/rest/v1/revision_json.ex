defmodule MataraWeb.Rest.V1.RevisionJSON do
  @fields [:id, :floor_id, :number, :frozen, :runtime, :handoff_rounds, :load_on_start]

  def show(%{revision: revision}), do: %{data: Map.take(revision, @fields)}
end
